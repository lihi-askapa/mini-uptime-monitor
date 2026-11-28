import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from app import create_app


class SessionKeyTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.key = self.root / 'session-key'
        self.key.write_text('a' * 64 + '\n')
        self.config = {'TESTING': True, 'PUBLIC_DEMO': True,
                       'DATABASE': str(self.root / 'checks.db')}
        self.environment = patch.dict(os.environ, {'SECRET_KEY_FILE': str(self.key)})
        self.environment.start()
        self.addCleanup(self.environment.stop)

    def test_signed_session_survives_app_restart_with_same_mounted_key(self):
        first = create_app(self.config)
        client = first.test_client()
        client.get('/', base_url='https://localhost')
        cookie = client.get_cookie('session')
        self.assertIsNotNone(cookie)
        restarted = create_app(self.config)
        data = restarted.session_interface.get_signing_serializer(restarted).loads(cookie.value)
        self.assertIn('csrf_token', data)

    def test_file_key_takes_precedence_over_environment_value(self):
        with patch.dict(os.environ, {'SECRET_KEY': 'b' * 64}):
            self.assertEqual(create_app(self.config).secret_key, 'a' * 64)

    def test_missing_key_file_does_not_fall_back_to_another_key(self):
        self.key.unlink()
        with patch.dict(os.environ, {'SECRET_KEY': 'b' * 64}):
            with self.assertRaisesRegex(ValueError, 'Cannot read'):
                create_app(self.config)

    def test_empty_key_file_is_rejected(self):
        self.key.write_text('\n')
        with self.assertRaisesRegex(ValueError, 'at least 32'):
            create_app(self.config)

    def test_short_key_file_is_rejected_without_disclosing_it(self):
        self.key.write_text('test-short-sensitive-value')
        with self.assertRaises(ValueError) as error:
            create_app(self.config)
        self.assertNotIn('test-short-sensitive-value', str(error.exception))
