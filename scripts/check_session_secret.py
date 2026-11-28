"""Verify CI secret injection and signed-session continuity without logging values."""
import os
import sys
import tempfile
from pathlib import Path

# Allow execution from the repository root with `python scripts/...`.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from app import create_app


def main():
    key = os.environ.get('SECRET_KEY', '')
    if len(key) < 32:
        raise SystemExit('The CI session secret is missing or too short.')
    if os.environ.get('SECRET_KEY_FILE'):
        raise SystemExit('This check must use the injected CI secret, not a file.')
    with tempfile.TemporaryDirectory() as directory:
        config = {'TESTING': True, 'PUBLIC_DEMO': True,
                  'DATABASE': str(Path(directory) / 'checks.db')}
        first = create_app(config)
        client = first.test_client()
        assert client.get('/', base_url='https://localhost').status_code == 200
        cookie = client.get_cookie('session')
        second = create_app(config)
        data = second.session_interface.get_signing_serializer(second).loads(cookie.value)
        assert 'csrf_token' in data
    print('CI secret injection verified: signed session remains valid after app recreation.')


if __name__ == '__main__':
    main()
