"""Create missing Pulse secret values without placing them in Terraform or logs.

Run after applying both environment roots. Existing values are never rotated.
"""
import json
import secrets
import re
import subprocess
import tempfile
import os

ACCOUNT = '944464821297'
REPOSITORY = 'lihi-askapa/mini-uptime-monitor'
AWS = ['aws', '--profile', 'pulse-personal', '--region', 'eu-north-1']


def call(arguments, payload=None, json_output=True):
    result = subprocess.run(arguments, input=payload, text=True, capture_output=True)
    if result.returncode:
        # Some CLI errors can echo supplied input. Do not relay raw output here.
        code = re.search(r'\((\w+)\) when calling (\w+)', result.stderr)
        detail = f'{code.group(2)}: {code.group(1)}' if code else f'CLI exit {result.returncode}'
        raise SystemExit('Secret setup failed (' + detail + '); secret input was not displayed.')
    return json.loads(result.stdout) if json_output and result.stdout.strip() else None


def main():
    identity = call(AWS + ['sts', 'get-caller-identity'])
    if identity['Account'] != ACCOUNT:
        raise SystemExit('Unexpected AWS account; no secrets changed.')
    for environment in ('dev', 'prod'):
        name = f'pulse/{environment}/session-key'
        metadata = call(AWS + ['secretsmanager', 'describe-secret', '--secret-id', name])
        if any('AWSCURRENT' in stages for stages in metadata.get('VersionIdsToStages', {}).values()):
            print(f'{environment}: existing session key retained.')
            continue
        payload = json.dumps({'SecretId': name, 'SecretString': secrets.token_hex(32)})
        # macOS AWS CLI cannot reliably reread a pipe as a JSON input file.
        # Use an owner-only temporary file, removed even if the request fails.
        with tempfile.NamedTemporaryFile(mode='w', prefix='pulse-secret-', suffix='.json') as temporary:
            os.fchmod(temporary.fileno(), 0o600)
            temporary.write(payload)
            temporary.flush()
            call(AWS + ['secretsmanager', 'put-secret-value', '--cli-input-json', 'file://' + temporary.name])
        print(f'{environment}: session key initialized; value not displayed.')
    existing = call(['gh', 'secret', 'list', '--repo', REPOSITORY, '--json', 'name'])
    if any(item['name'] == 'PULSE_CI_SESSION_KEY' for item in existing):
        print('GitHub: existing CI-only session secret retained.')
    else:
        call(['gh', 'secret', 'set', 'PULSE_CI_SESSION_KEY', '--repo', REPOSITORY], secrets.token_hex(32), json_output=False)
        print('GitHub: CI-only session secret configured; value not displayed.')


if __name__ == '__main__':
    main()
