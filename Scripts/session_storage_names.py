"""Trusted tab/namespace identifiers shared by preparation and installation."""
import hashlib
import re

GUID = re.compile(r'[a-fA-F0-9]{8}[_-][a-fA-F0-9]{4}[_-][a-fA-F0-9]{4}[_-][a-fA-F0-9]{4}[_-][a-fA-F0-9]{12}')


def valid_tab(value):
    try:
        return isinstance(value,str) and 0 < len(value.encode('utf-8')) <= 512 and '\0' not in value
    except UnicodeError:
        return False


def valid_namespace(value):
    return isinstance(value,str) and GUID.fullmatch(value) is not None


def namespace_for_tab(tab):
    if not valid_tab(tab):
        raise RuntimeError('Invalid trusted tab identifier')
    value=hashlib.sha1(('TAIGA session namespace v1:'+tab).encode()).hexdigest()[:32]
    return '_'.join((value[:8],value[8:12],value[12:16],value[16:20],value[20:]))


