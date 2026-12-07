"""Bounded relationship-preserving projection; never decrypts or logs values."""
from collections import Counter, defaultdict
import json
import re


MAPPING = {
    'name_info': {'full': 'NAME_FULL', 'given': 'NAME_FIRST', 'middle': 'NAME_MIDDLE',
        'family': 'NAME_LAST', 'last_first': 'NAME_LAST_FIRST',
        'last_conjunction': 'NAME_LAST_CONJUNCTION', 'last_second': 'NAME_LAST_SECOND',
        'honorific': 'NAME_HONORIFIC_PREFIX', 'alt_full_name': 'ALTERNATIVE_FULL_NAME',
        'alt_given_name': 'ALTERNATIVE_GIVEN_NAME', 'alt_family_name': 'ALTERNATIVE_FAMILY_NAME'},
    'email_info': {'email': 'EMAIL_ADDRESS'},
    'phone_number': {'number': 'PHONE_HOME_WHOLE_NUMBER'},
    'company_info': {'company_name': 'COMPANY_NAME'},
    'username_info': {},
    'address': {'country_code': 'ADDRESS_HOME_COUNTRY', 'city': 'ADDRESS_HOME_CITY',
        'state': 'ADDRESS_HOME_STATE', 'zip_code': 'ADDRESS_HOME_ZIP',
        'sorting_code': 'ADDRESS_HOME_SORTING_CODE', 'dependent_locality': 'ADDRESS_HOME_DEPENDENT_LOCALITY',
        'street_name': 'ADDRESS_HOME_STREET_NAME', 'house_number': 'ADDRESS_HOME_HOUSE_NUMBER',
        'apt': 'ADDRESS_HOME_APT_NUM', 'apt_type': 'ADDRESS_HOME_APT_TYPE',
        'house_number_and_apt': 'ADDRESS_HOME_HOUSE_NUMBER_AND_APT', 'floor': 'ADDRESS_HOME_FLOOR',
        'subpremis': 'ADDRESS_HOME_SUBPREMISE', 'address_home_street_location': 'ADDRESS_HOME_STREET_LOCATION',
        'address_home_street_location_and_locality': 'ADDRESS_HOME_STREET_LOCATION_AND_LOCALITY'},
}


def _text(value):
    if not isinstance(value, str) or '\0' in value:
        raise ValueError('Invalid source autofill text')
    try:
        if len(value.encode('utf-16-le')) > 4096:
            raise ValueError('Source autofill field exceeds its limit')
    except UnicodeError:
        raise ValueError('Invalid source autofill encoding') from None
    return value.strip()


def _identifier(value):
    if not isinstance(value, str) or not value or len(value) > 128 or '\0' in value:
        raise ValueError('Invalid source record identifier')
    return value


def _merge(maps):
    merged = {}
    for fields in maps:
        for key, value in fields.items():
            if key in merged and merged[key] != value:
                return None
            merged[key] = value
    return merged


def _fields(kind, model, retained):
    result = {}
    for source, target in MAPPING[kind].items():
        value = _text(model.get(source, ''))
        if value:
            if target == 'ADDRESS_HOME_COUNTRY':
                if not re.fullmatch(r'[A-Za-z]{2}', value):
                    raise ValueError('Invalid source country code')
                value = value.upper()
            result[target] = value
    if kind == 'address':
        lines = model.get('street_address', [])
        if not isinstance(lines, list) or len(lines) > 3:
            raise ValueError('Invalid source street address')
        street = '\n'.join(_text(v) for v in lines).strip()
        if street:
            result['ADDRESS_HOME_STREET_ADDRESS'] = street
    for key, value in model.items():
        if key in MAPPING[kind] or key.endswith('_status') or key == 'street_address':
            continue
        if isinstance(value, str) and _text(value):
            # Retain original formatted address only when it carries distinct
            # text beyond the portable multiline street representation.
            if kind == 'address' and key == 'home_address' and _text(value) == result.get('ADDRESS_HOME_STREET_ADDRESS'):
                continue
            retained[kind + '.' + key] += 1
        elif isinstance(value, (dict, list)) and value:
            retained[kind + '.' + key] += 1
        elif not isinstance(value, (str, dict, list)) and value is not None:
            retained[kind + '.' + key] += 1
    return result


def project_records(records):
    """Return deterministic native entries and aggregate unresolved-field counts.

    Each row contains guid/type_id/parent_guid/model_data. Callers preserve the
    complete original graph separately. This function never mutates its input.
    """
    if not isinstance(records, list) or len(records) > 50000:
        raise ValueError('Source autofill record count exceeds its limit')
    try:
        encoded_size = len(json.dumps(records, ensure_ascii=False, allow_nan=False).encode())
    except (ValueError, TypeError, UnicodeError, RecursionError):
        raise ValueError('Invalid source autofill graph') from None
    if encoded_size > 128 * 1024 * 1024:
        raise ValueError('Source autofill graph exceeds its limit')
    by_id = {}
    roots = {}
    for row in records:
        if not isinstance(row, dict):
            raise ValueError('Invalid source autofill record')
        guid = _identifier(row.get('guid'))
        kind = row.get('type_id')
        model = row.get('model_data')
        if (guid in by_id or not isinstance(kind, str)
                or kind not in {'autofill_profile', *MAPPING} or not isinstance(model, dict)
                or any(not isinstance(key, str) for key in model)):
            raise ValueError('Duplicate, unknown or malformed source autofill record')
        by_id[guid] = row
        if kind == 'autofill_profile':
            if row.get('parent_guid') not in (None, ''):
                raise ValueError('A source root has a parent')
            roots[guid] = row
    retained = Counter()
    portable = {}
    children = defaultdict(list)
    for guid, row in by_id.items():
        if row['type_id'] == 'autofill_profile':
            continue
        parent = _identifier(row.get('parent_guid'))
        if parent not in roots:
            raise ValueError('Source autofill parent is missing')
        children[parent].append(guid)
        portable[guid] = _fields(row['type_id'], row['model_data'], retained)
    counts = Counter(staleUsageGroups=0, crossRootUsageGroups=0, conflictingUsageGroups=0)
    projected = {}
    for root_id in sorted(roots):
        model = roots[root_id]['model_data']
        language = _text(model.get('language_code', ''))
        if language and not re.fullmatch(r'[A-Za-z]{2,8}(?:-[A-Za-z0-9]{1,8})*', language):
            raise ValueError('Invalid source language code')
        candidates = []
        child_ids = sorted(children[root_id])
        combined = _merge(portable[k] for k in child_ids)
        if combined:
            candidates.append(combined)
        usages = model.get('usage_info', {})
        if not isinstance(usages, dict) or len(usages) > 50000:
            raise ValueError('Invalid source usage collection')
        for owner in usages.values():
            if not isinstance(owner, dict) or not isinstance(owner.get('usages', []), list):
                raise ValueError('Invalid source usage collection')
            for usage in owner.get('usages', []):
                ids = usage.get('field_list') if isinstance(usage, dict) else None
                if not isinstance(ids, list) or len(ids) > 1000 or any(not isinstance(k, str) for k in ids):
                    raise ValueError('Invalid source usage references')
                if any(k not in portable for k in ids):
                    counts['staleUsageGroups'] += 1
                    continue
                if any(by_id[k]['parent_guid'] != root_id for k in ids):
                    counts['crossRootUsageGroups'] += 1
                    continue
                fields = _merge(portable[k] for k in ids)
                if fields is None:
                    counts['conflictingUsageGroups'] += 1
                elif fields:
                    candidates.append(fields)
        # Independent partial entries preserve every portable child value that
        # cannot safely be paired. No Cartesian combination is ever produced.
        candidates.extend(portable[k] for k in child_ids if portable[k])
        unique = sorted({tuple(sorted(fields.items())) for fields in candidates})
        sets = [frozenset(fields) for fields in unique]
        containing = defaultdict(set)
        for index, tokens in enumerate(sets):
            for token in tokens:
                containing[token].add(index)
        largest = max(map(len, sets), default=0)
        maximal = []
        for fields, tokens in zip(unique, sets):
            if len(tokens) == largest:
                maximal.append(dict(fields))
                continue
            possible = min((containing[token] for token in tokens), key=len)
            if not any(tokens < sets[index] for index in possible):
                maximal.append(dict(fields))
        for fields in maximal:
            fields.setdefault('ADDRESS_HOME_COUNTRY', '')
            fingerprint = (language, tuple(sorted(fields.items())))
            projected.setdefault(fingerprint, set()).add(root_id)
    entries = [{'sourceRoots': sorted(projected[fingerprint]), 'address': {
        'languageCode': fingerprint[0], 'fields': [{'type': key, 'value': value}
            for key, value in fingerprint[1]]}} for fingerprint in sorted(projected)]
    return {'entries': entries, 'counts': {'records': len(records), 'roots': len(roots),
        'nativeEntries': len(entries), **dict(counts), 'retainedOnlyFields': dict(sorted(retained.items())),
        'allSourceFieldsNativePortable': not bool(retained)}}
