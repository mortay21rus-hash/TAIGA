"""Check the real download protobuf wire contract using owned synthetic bytes.

An old TAIGA checkpoint stored its resume flag at field 36. The new upstream
request-mode field must coexist without reinterpreting that persisted boolean.
No browser profile or real download is opened.
"""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import subprocess


PROTO = 'components/download/database/proto/download_entry.proto'
MESSAGE = 'download_pb.InProgressInfo'


def check(protoc, root):
    def codec(mode, data):
        result = subprocess.run([str(protoc), '--proto_path=' + str(root),
                                 '--' + mode + '=' + MESSAGE, PROTO],
                                input=data, cwd=root, capture_output=True, check=True)
        return result.stdout

    # Hand-encoded protobuf: field 36, varint wire type, boolean true.
    legacy = bytes.fromhex('a0 02 01')
    decoded = codec('decode', legacy).decode()
    assert 'taiga_resume_after_exit: true' in decoded, \
        'Legacy TAIGA resume checkpoint was reinterpreted as a fetch mode: ' + decoded
    assert 'fetch_request_mode:' not in decoded, 'Legacy bytes invented an HTTP fetch mode'

    cases = 0
    for resume in (False, True):
        for mode in (0, 1, 2, 3, 4):
            text = (f'taiga_resume_after_exit: {str(resume).lower()}\n'
                    f'fetch_request_mode: {mode}\n').encode()
            encoded = codec('encode', text)
            fields = dict(line.split(': ', 1) for line in codec('decode', encoded).decode().splitlines())
            assert fields == {'taiga_resume_after_exit': str(resume).lower(),
                              'fetch_request_mode': str(mode)}
            # The existing field stays 36; the new private-fork field is 50001.
            assert bytes.fromhex('a0 02') + bytes([int(resume)]) in encoded
            assert bytes.fromhex('88 b5 18') + bytes([mode]) in encoded
            cases += 1
    return {'complete': True, 'legacyResumeRetained': True,
            'legacyFetchModeNotInvented': True, 'independentModeAndResumeCases': cases,
            'protoSHA256': sha256((root / PROTO).read_bytes()).hexdigest(),
            'syntheticBytesOnly': True, 'userProfileTouched': False}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--protoc', type=Path, required=True)
    parser.add_argument('--proto-root', type=Path, required=True)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    proof = check(args.protoc.resolve(strict=True), args.proto_root.resolve(strict=True))
    if args.report:
        args.report.write_text(json.dumps(proof, indent=2) + '\n')
    print(json.dumps(proof))
