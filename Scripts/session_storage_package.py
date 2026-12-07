"""Validate and compose the session portion of a cold website-data package."""
from copy import deepcopy
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess

import taiga_update as update
from session_storage_names import valid_tab, valid_namespace, namespace_for_tab

SESSION_COMPONENTS=frozenset(('Session Storage','Preferences'))
SESSION_PLAN='Imported Session.json'
SHA256=re.compile(r'[a-f0-9]{64}')


def require_regular_tree(path):
    value=path.lstat()
    if value.st_uid!=os.getuid() or not (stat.S_ISDIR(value.st_mode) or stat.S_ISREG(value.st_mode)):
        raise RuntimeError('Storage packages require ordinary owned files and directories')
    if stat.S_ISDIR(value.st_mode):
        for child in path.iterdir():require_regular_tree(child)


def read_bytes(path,limit):
    with os.fdopen(os.open(path,os.O_RDONLY|os.O_NONBLOCK|os.O_NOFOLLOW|os.O_CLOEXEC),'rb') as stream:
        before=update.checked_file(stream.fileno())
        if before.st_size>limit:raise RuntimeError('Session document exceeds the size limit')
        data=stream.read(limit+1)
        after=os.fstat(stream.fileno())
        if len(data)>limit or (before.st_ino,before.st_mtime_ns,before.st_size)!=(after.st_ino,after.st_mtime_ns,after.st_size):
            raise RuntimeError('Session document changed while being read')
        return data


def unique_json(pairs):
    result={}
    for key,value in pairs:
        if key in result:raise RuntimeError('Ambiguous session JSON fields')
        result[key]=value
    return result


def read_json(path,limit):return json.loads(read_bytes(path,limit),object_pairs_hook=unique_json)


def require_session_engine(app):
    if (app.engine.get('features',{}).get('sessionStorageRestore') is not True
            or (app.bundle!='app.taiga.browser.dev' and app.engine.get('verified') is not True)):
        raise RuntimeError('Session transfer requires the supported verified session-storage engine')


def validate_document(app,data):
    helper=app.path/'Contents/Helpers/TAIGA Session Codec'
    if helper.is_symlink() or not helper.is_file():
        raise RuntimeError('The application has no native saved-session codec')
    value=helper.stat()
    if value.st_uid not in (0,os.getuid()) or not os.access(helper,os.X_OK):
        raise RuntimeError('The native saved-session codec is not executable')
    if len(data)>20*1024*1024:raise RuntimeError('Saved session exceeds the size limit')
    process=subprocess.run([str(helper),'--validate-saved-session'],input=data,capture_output=True,timeout=30)
    if process.returncode or len(process.stdout)>4*1024*1024:
        raise RuntimeError('Native saved-session validation failed')
    record=json.loads(process.stdout,object_pairs_hook=unique_json)
    ids=record.get('tabIDs') if isinstance(record,dict) else None
    if (not isinstance(record,dict) or type(record.get('version')) is not int or record['version']!=1
            or record.get('savedSessionSHA256')!=hashlib.sha256(data).hexdigest()
            or not isinstance(ids,list) or any(not valid_tab(tab) for tab in ids) or len(ids)!=len(set(ids))
            or record.get('selected') is not None and record['selected'] not in ids):
        raise RuntimeError('Native saved-session result is incomplete')
    return record


def validate_namespaces(saved):
    if (not isinstance(saved,dict) or len(saved)>4096
            or any(not valid_tab(tab) or not isinstance(space,str) or space and not valid_namespace(space) for tab,space in saved.items())):
        raise RuntimeError('Invalid native session namespace bindings')
    effective=[space or namespace_for_tab(tab) for tab,space in saved.items()]
    if len(set(effective))!=len(effective):raise RuntimeError('Native session namespace bindings collide')


def compose_session(existing,imported):
    result=deepcopy(existing)
    additions={tab['id']:deepcopy(tab) for tab in imported['tabs']}
    previous_ids={tab['id'] for tab in existing['tabs']}
    rows=[]
    for tab in existing['tabs']:
        incoming=additions.pop(tab['id'],None)
        if incoming is not None:
            if tab.get('url')==incoming.get('url') and 'favicon' not in incoming and 'favicon' in tab:
                incoming['favicon']=tab['favicon']
            rows.append(incoming)
        else:rows.append(deepcopy(tab))
    rows.extend(additions.values());result['tabs']=rows
    selected=existing.get('selected') if existing.get('selected') in previous_ids else imported.get('selected')
    result['selected']=selected if any(tab['id']==selected for tab in rows) else rows[0]['id'] if rows else None
    return result


def read_transfer(folder,baseline,app):
    require_session_engine(app)
    folder=Path(folder).expanduser().resolve(strict=True)
    update.private_dir(folder);require_regular_tree(folder)
    if {p.name for p in folder.iterdir()}!={'manifest.json',SESSION_PLAN,*SESSION_COMPONENTS}:
        raise RuntimeError('Incomplete session transfer preparation')
    stamp=update.profile_hash(folder)
    record=read_json(folder/'manifest.json',1024*1024)
    fields=('databaseHash','preferencesHash','baselineDatabaseHash','baselinePreferencesHash','importedSessionHash','sessionSHA256','sourceIdentitySHA256')
    if (not isinstance(record,dict) or record.get('verified') is not True
            or any(not isinstance(record.get(key),str) or not SHA256.fullmatch(record[key]) for key in fields)):
        raise RuntimeError('Invalid session transfer preparation manifest')
    if (update.profile_hash(folder/'Session Storage')!=record['databaseHash']
            or update.file_hash(folder/'Preferences')!=record['preferencesHash']
            or update.file_hash(folder/SESSION_PLAN)!=record['importedSessionHash']):
        raise RuntimeError('Session transfer failed integrity verification')
    if (update.profile_hash(baseline/'Session Storage')!=record['baselineDatabaseHash']
            or update.file_hash(baseline/'Preferences')!=record['baselinePreferencesHash']):
        raise RuntimeError('The session transfer baseline changed')
    raw=read_bytes(folder/SESSION_PLAN,20*1024*1024);validation=validate_document(app,raw)
    imported=json.loads(raw,object_pairs_hook=unique_json)
    ids=validation['tabIDs'];prefix='session-import-'+record['sourceIdentitySHA256']+'-'
    if (type(record.get('importedTabs')) is not int or record['importedTabs']!=len(ids) or not ids
            or any(not tab.startswith(prefix) or not re.fullmatch(r'[1-9][0-9]*',tab[len(prefix):]) for tab in ids)):
        raise RuntimeError('Imported session identities do not match the source snapshot')
    prefs=read_json(folder/'Preferences',32*1024*1024)
    taiga=prefs.get('taiga') if isinstance(prefs,dict) else None
    saved=taiga.get('session_storage_tabs') if isinstance(taiga,dict) else None
    validate_namespaces(saved)
    if any(not valid_namespace(saved.get(tab)) for tab in ids):raise RuntimeError('Imported tabs have no native namespace bindings')
    if stamp!=update.profile_hash(folder):raise RuntimeError('Session transfer changed during validation')
    return folder,record,imported,prefs,stamp


def prepare_session(folder,baseline,prepared,data,profile,app):
    transfer,record,imported,prefs,stamp=read_transfer(folder,prepared,app)
    if (update.profile_hash(baseline/'Session Storage')!=record['baselineDatabaseHash']
            or update.file_hash(baseline/'Preferences')!=record['baselinePreferencesHash']):
        raise RuntimeError('The live session transfer baseline changed')
    session_file=data/('session-'+profile+'.json')
    raw=read_bytes(session_file,20*1024*1024) if session_file.exists() or session_file.is_symlink() else b'{"tabs":[]}'
    validate_document(app,raw)
    existing=json.loads(raw,object_pairs_hook=unique_json)
    merged=compose_session(existing,imported)
    encoded=json.dumps(merged,ensure_ascii=False).encode()
    validated=validate_document(app,encoded)
    saved=prefs['taiga']['session_storage_tabs']
    for tab in validated['tabIDs']:saved.setdefault(tab,'')
    validate_namespaces(saved)
    return {'folder':transfer,'stamp':stamp,'record':record,'importedIDs':[tab['id'] for tab in imported['tabs']],
            'preferences':prefs,'session':merged,'file':session_file.name}


def copy_to_package(spec,package,native):
    update.copy(spec['folder']/'Session Storage',native/'Session Storage')
    update.write_json(native/'Preferences',spec['preferences'])
    root=package/'root-data';root.mkdir(mode=0o700)
    update.write_json(root/spec['file'],spec['session'])
    record={'file':spec['file'],'hash':update.file_hash(root/spec['file']),
            'sourceSnapshotSHA256':spec['record']['sessionSHA256'],
            'sourceIdentitySHA256':spec['record']['sourceIdentitySHA256'],'importedIDs':spec['importedIDs']}
    if update.profile_hash(spec['folder'])!=spec['stamp']:
        raise RuntimeError('Session transfer changed during packaging')
    return record


def validate_payload(root,native,record,profile,app):
    require_session_engine(app)
    fields={'file','hash','sourceSnapshotSHA256','sourceIdentitySHA256','importedIDs'}
    if (not isinstance(record,dict) or set(record)!=fields or record['file']!='session-'+profile+'.json'
            or any(not isinstance(record[k],str) or not SHA256.fullmatch(record[k]) for k in ('hash','sourceSnapshotSHA256','sourceIdentitySHA256'))):
        raise RuntimeError('Invalid package session identity')
    ids=record['importedIDs'];prefix='session-import-'+record['sourceIdentitySHA256']+'-'
    if (not isinstance(ids,list) or not ids or any(not valid_tab(tab) for tab in ids) or len(ids)!=len(set(ids))
            or any(not tab.startswith(prefix) or not re.fullmatch(r'[1-9][0-9]*',tab[len(prefix):]) for tab in ids)):
        raise RuntimeError('Invalid imported package tab identities')
    require_regular_tree(root)
    if {p.name for p in root.iterdir()}!={record['file']} or update.file_hash(root/record['file'])!=record['hash']:
        raise RuntimeError('Package root session failed integrity verification')
    checked=validate_document(app,read_bytes(root/record['file'],20*1024*1024))
    if not set(ids)<=set(checked['tabIDs']):raise RuntimeError('Package session lost an imported tab')
    prefs=read_json(native/'Preferences',32*1024*1024)
    taiga=prefs.get('taiga') if isinstance(prefs,dict) else None
    saved=taiga.get('session_storage_tabs') if isinstance(taiga,dict) else None
    validate_namespaces(saved)
    if not set(checked['tabIDs'])<=set(saved) or any(not valid_namespace(saved.get(tab)) for tab in ids):
        raise RuntimeError('Package native namespaces and saved tabs disagree')
