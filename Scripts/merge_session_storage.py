#!/usr/bin/env python3
"""Reconcile per-tab Session Storage rows without opening personal profiles."""
from copy import deepcopy
from dataclasses import dataclass, field
from contextlib import ExitStack
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
from tempfile import TemporaryDirectory

from import_form_history import source_stamp
from merge_local_storage import closed_database, entries, snapshot
from merge_quota_storage import synchronize
from merge_service_workers import database_rows, write_database
import taiga_update as update

MAX_ID = (1 << 63) - 1
from session_storage_names import valid_tab, valid_namespace, namespace_for_tab


def number(value):
    if not isinstance(value,bytes) or not re.fullmatch(rb'0|[1-9][0-9]{0,18}',value) or int(value)>=MAX_ID:
        raise RuntimeError('Invalid Session Storage map identifier')
    return int(value)


@dataclass
class Index:
    namespaces: dict = field(default_factory=dict)
    maps: dict = field(default_factory=dict)
    counter: int = 0


def analyze(rows):
    result=Index()
    if not isinstance(rows,dict):
        raise RuntimeError('Invalid Session Storage row collection')
    if not rows:
        return result
    if rows.get(b'version')!=b'1':
        raise RuntimeError('Unsupported Session Storage schema')
    # Current Chromium computes this counter from metadata. Older schema-1
    # writers also persist it, so it can reserve IDs above the present rows.
    if b'next-map-id' in rows:
        result.counter=number(rows[b'next-map-id'])
    owners={}
    for key,value in rows.items():
        if not isinstance(key,bytes) or not isinstance(value,bytes):
            raise RuntimeError('Invalid Session Storage row types')
        if key in (b'version',b'next-map-id'):
            continue
        if key.startswith(b'namespace-'):
            try:
                space=key[10:46].decode('ascii')
                storage_key=key[47:]
                storage_key.decode('utf-8')
            except UnicodeError:
                raise RuntimeError('Invalid Session Storage namespace metadata') from None
            if not valid_namespace(space) or key[46:47]!=b'-' or not storage_key or b'\0' in storage_key:
                raise RuntimeError('Invalid Session Storage namespace metadata')
            ident=number(value)
            if ident in owners and owners[ident]!=storage_key:
                raise RuntimeError('A shared Session Storage map crosses storage keys')
            owners[ident]=storage_key
            result.namespaces.setdefault(space,{})[storage_key]=ident
        elif key.startswith(b'map-'):
            parts=key.split(b'-',2)
            if len(parts)!=3:
                raise RuntimeError('Invalid Session Storage data key')
            ident=number(parts[1])
            # Preserve script keys and values as opaque bytes, including empty
            # keys and binary UTF-16 values. Only native prefixes are rewritten.
            result.maps.setdefault(ident,{})[parts[2]]=value
        else:
            raise RuntimeError('Unsupported Session Storage schema row')
    return result


def merge_records(source,baseline,bindings,preferences):
    incoming,previous=analyze(source),analyze(baseline)
    if (not isinstance(bindings,dict) or not 0 < len(bindings)<=4096
            or any(not valid_tab(tab) or not valid_namespace(space) for tab,space in bindings.items())
            or not isinstance(preferences,dict)):
        raise RuntimeError('Invalid Session Storage transfer bindings')
    merged=deepcopy(preferences)
    taiga=merged.setdefault('taiga',{})
    if not isinstance(taiga,dict):
        raise RuntimeError('Invalid target TAIGA preferences')
    saved=taiga.setdefault('session_storage_tabs',{})
    if (not isinstance(saved,dict) or len(set(saved)|set(bindings))>4096
            or any(not valid_tab(tab) or not isinstance(space,str) or (space and not valid_namespace(space)) for tab,space in saved.items())):
        raise RuntimeError('Invalid saved native namespace preferences')
    effective={tab:space or namespace_for_tab(tab) for tab,space in saved.items()}
    if len(set(effective.values()))!=len(effective):
        raise RuntimeError('Target tabs share an invalid native namespace binding')
    owned={space:tab for tab,space in effective.items()}
    targets={}
    for tab in bindings:
        space=effective.get(tab,namespace_for_tab(tab))
        if space in owned and owned[space]!=tab:
            raise RuntimeError('Imported Session Storage collides with an independent target tab')
        if space in previous.namespaces and tab not in effective:
            raise RuntimeError('A native target namespace has no matching trusted tab binding')
        owned[space]=tab
        targets[tab]=space
    namespaces=deepcopy(previous.namespaces)
    for tab,space in targets.items():
        namespaces.pop(space,None)
        saved[tab]=space
    source_maps={ident for source_space in bindings.values() for ident in incoming.namespaces.get(source_space,{}).values()}
    all_previous=set(previous.maps)|{ident for maps in previous.namespaces.values() for ident in maps.values()}
    next_id=max(previous.counter,max(all_previous,default=-1)+1)
    remapped={}
    for ident in sorted(source_maps):
        if next_id>=MAX_ID-1:
            raise RuntimeError('Session Storage identifier range is exhausted')
        remapped[ident]=next_id
        next_id+=1
    for tab,source_space in bindings.items():
        source_areas=incoming.namespaces.get(source_space,{})
        if source_areas:
            namespaces[targets[tab]]={key:remapped[ident] for key,ident in source_areas.items()}
    retained={ident for maps in namespaces.values() for ident in maps.values()}
    data={ident:rows for ident,rows in previous.maps.items() if ident in retained}
    data.update({remapped[ident]:incoming.maps.get(ident,{}) for ident in source_maps})
    rows={b'version':b'1',b'next-map-id':str(next_id).encode()}
    for space,areas in namespaces.items():
        for key,ident in areas.items():
            rows[b'namespace-'+space.encode()+b'-'+key]=str(ident).encode()
    for ident,values in data.items():
        for key,value in values.items():
            rows[b'map-'+str(ident).encode()+b'-'+key]=value
    analyze(rows)
    return rows,merged,{'importedTabs':len(bindings),'importedMaps':len(source_maps),
        'emptyImportedTabs':sum(not incoming.namespaces.get(space) for space in bindings.values()),
        'retainedIndependentNamespaces':len(previous.namespaces.keys()-targets.values()),
        'sourceNamespacesOutsideBindings':len(incoming.namespaces.keys()-set(bindings.values())),
        'dataRows':sum(len(values) for values in data.values())}


def read_snapshot_file(path,limit):
    descriptor=os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK|os.O_CLOEXEC)
    with os.fdopen(descriptor,'rb') as stream:
        before=os.fstat(stream.fileno())
        if not stat.S_ISREG(before.st_mode) or before.st_uid!=os.getuid() or before.st_size>limit:
            raise RuntimeError('Expected a bounded ordinary owned snapshot file')
        data=stream.read(limit+1)
        stamp=source_stamp(before)
        if len(data)>limit or source_stamp(os.fstat(stream.fileno()))!=stamp or source_stamp(path.stat())!=stamp:
            raise RuntimeError('Snapshot file changed while being read')
    return data,stamp


def unique_json(pairs):
    result={}
    for key,value in pairs:
        if key in result:
            raise RuntimeError('Duplicate snapshot JSON fields')
        result[key]=value
    return result


def export_bindings(tool,data,identity,include_plan=False,favicon_cache=None):
    arguments=[str(tool),identity]+(['--include-session-plan'] if include_plan else [])
    if favicon_cache is not None:
        if not include_plan:raise RuntimeError('Favicon import requires the explicit private session plan')
        arguments+=['--favicon-cache',str(favicon_cache)]
    process=subprocess.run(arguments,input=data,capture_output=True,timeout=30)
    if process.returncode or len(process.stdout)>(44 if include_plan else 2)*1024*1024:
        raise RuntimeError('Native session association replay failed')
    record=json.loads(process.stdout,object_pairs_hook=unique_json)
    digest=hashlib.sha256(identity.encode()).hexdigest()
    if (not isinstance(record,dict) or type(record.get('version')) is not int or record['version']!=1
            or record.get('sessionSHA256')!=hashlib.sha256(data).hexdigest()
            or record.get('sourceIdentitySHA256')!=digest or record.get('unboundTabIDs')!=[]
            or not isinstance(record.get('bindings'),dict)
            or type(record.get('importedTabs')) is not int or not 0<record['importedTabs']<=4096
            or len(record['bindings'])!=record['importedTabs']):
        raise RuntimeError('Session association snapshot is incomplete or mismatched')
    prefix='session-import-'+digest+'-'
    for tab,space in record['bindings'].items():
        suffix=tab[len(prefix):] if isinstance(tab,str) and tab.startswith(prefix) else ''
        if not re.fullmatch(r'[1-9][0-9]*',suffix) or not valid_namespace(space):
            raise RuntimeError('Session associations do not belong to the source identity')
    if include_plan:
        encoded=record.get('savedSessionJSON')
        if (not isinstance(encoded,str) or len(encoded.encode())>20*1024*1024
                or hashlib.sha256(encoded.encode()).hexdigest()!=record.get('savedSessionSHA256')):
            raise RuntimeError('Native session plan does not match its content hash')
        plan=json.loads(encoded,object_pairs_hook=unique_json)
        tabs=plan.get('tabs') if isinstance(plan,dict) else None
        if (not isinstance(tabs,list) or len(tabs)!=record['importedTabs']
                or any(not isinstance(tab,dict) or not valid_tab(tab.get('id')) for tab in tabs)
                or {tab['id'] for tab in tabs}!=set(record['bindings'])
                or plan.get('selected') not in record['bindings']):
            raise RuntimeError('Native session plan and namespace associations disagree')
    return record


def merge(tool,source,baseline,source_session,source_identity,bindings_tool,preferences,destination,favicon_cache=None):
    tool,bindings_tool=[Path(p).resolve(strict=True) for p in (tool,bindings_tool)]
    source,baseline,source_session,preferences,destination=[Path(p).absolute() for p in (source,baseline,source_session,preferences,destination)]
    if (destination.exists() or destination.is_symlink() or source.resolve()==baseline.resolve()
            or any(p.is_symlink() for p in (source,baseline,source_session,preferences))
            or any(update.paths_overlap(destination,p) for p in (source.parent,baseline.parent,source_session,preferences))):
        raise RuntimeError('Use distinct input profiles and a new separate preparation directory')
    if not isinstance(source_identity,str) or not source_identity.startswith('/') or len(source_identity.encode())>4096 or '\0' in source_identity:
        raise RuntimeError('Expected the canonical original session identity')
    if favicon_cache is not None:
        favicon_cache=Path(favicon_cache).absolute()
        if (favicon_cache.is_symlink() or favicon_cache.exists() and not favicon_cache.is_file()
                or update.paths_overlap(destination,favicon_cache)):
            raise RuntimeError('Use an ordinary optional favicon snapshot outside the destination')
    icon_stamp=source_stamp(favicon_cache.stat()) if favicon_cache is not None and favicon_cache.exists() else None
    update.private_dir(destination.parent)
    with ExitStack() as locks:
        for directory in sorted((source,baseline)):
            locks.enter_context(closed_database(directory))
        session_data,session_stamp=read_snapshot_file(source_session,64*1024*1024)
        pref_data,pref_stamp=read_snapshot_file(preferences,32*1024*1024)
        associations=export_bindings(bindings_tool,session_data,source_identity,include_plan=True,favicon_cache=favicon_cache)
        saved=json.loads(pref_data,object_pairs_hook=unique_json)
        with TemporaryDirectory(prefix='.taiga-session-storage-',dir=destination.parent) as temporary:
            work=Path(temporary)
            source_stamp_before=snapshot(source,work/'source')
            baseline_stamp_before=snapshot(baseline,work/'baseline')
            baseline_hash=update.profile_hash(baseline)
            rows,prefs,proof=merge_records(database_rows(tool,work/'source'),database_rows(tool,work/'baseline'),associations['bindings'],saved)
            ready=work/'prepared';ready.mkdir(mode=0o700)
            write_database(tool,ready/'Session Storage',rows)
            update.write_json(ready/'Preferences',prefs)
            with os.fdopen(os.open(ready/'Imported Session.json',os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600),'wb') as stream:
                stream.write(associations['savedSessionJSON'].encode())
            if (entries(source)!=source_stamp_before or entries(baseline)!=baseline_stamp_before
                    or source_stamp(source_session.stat())!=session_stamp or source_stamp(preferences.stat())!=pref_stamp
                    or icon_stamp is not None and source_stamp(favicon_cache.stat())!=icon_stamp):
                raise RuntimeError('An input profile changed during native session preparation')
            proof.update(verified=True,sourceUnchanged=True,baselineUnchanged=True,
                         sessionSHA256=associations['sessionSHA256'],sourceIdentitySHA256=associations['sourceIdentitySHA256'],
                         databaseHash=update.profile_hash(ready/'Session Storage'),preferencesHash=update.file_hash(ready/'Preferences'),
                         baselineDatabaseHash=baseline_hash,baselinePreferencesHash=hashlib.sha256(pref_data).hexdigest(),
                         importedSessionHash=update.file_hash(ready/'Imported Session.json'),
                         importedFaviconTabs=sum(bool(tab.get('favicon')) for tab in json.loads(associations['savedSessionJSON'])['tabs']))
            update.write_json(ready/'manifest.json',proof)
            synchronize(ready)
            if destination.exists() or destination.is_symlink():
                raise RuntimeError('The preparation destination appeared during the merge')
            os.rename(ready,destination)
            update.sync_dir(destination.parent)
            return proof


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    for name in ('tool','source','baseline','source-session','bindings-tool','preferences','destination'):
        parser.add_argument('--'+name,type=Path,required=True)
    parser.add_argument('--source-identity',required=True)
    parser.add_argument('--favicon-cache',type=Path)
    args=parser.parse_args()
    try:
        result=merge(args.tool,args.source,args.baseline,args.source_session,args.source_identity,args.bindings_tool,args.preferences,args.destination,args.favicon_cache)
        print(json.dumps(result,sort_keys=True))
    except (OSError,ValueError,RuntimeError,subprocess.SubprocessError):
        parser.exit(1,'Cannot prepare consistent native Session Storage\n')


if __name__=='__main__':main()
