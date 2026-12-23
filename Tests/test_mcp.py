import importlib.util
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import tempfile
from threading import Thread
import unittest
from unittest.mock import patch
import urllib.request

spec = importlib.util.spec_from_file_location('taiga_mcp', Path(__file__).resolve().parents[1] / 'Scripts/taiga_mcp.py')
mcp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mcp)

@contextmanager
def local_server(status=200, location=None, bodies=None):
    requests = []

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            self.do_GET()

        def do_GET(self):
            requests.append((self.path, self.headers.get('Authorization')))
            body = self.rfile.read(int(self.headers.get('Content-Length', '0')))
            if bodies is not None:
                bodies.append(json.loads(body))
            self.send_response(status)
            if location:
                self.send_header('Location', location)
            self.end_headers()
            self.wfile.write(b'{"result": "fixture"}')

    with ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
        worker = Thread(target=server.serve_forever, kwargs={'poll_interval': 0.01}, daemon=True)
        worker.start()
        try:
            yield server.server_port, requests
        finally:
            server.shutdown()
            worker.join()


class LocalTransportTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.object(urllib.request, '_opener', None))

    def control_file(self, directory, port, **metadata):
        path = Path(directory) / 'control.json'
        path.write_text(json.dumps({'port': str(port), 'token': 'owned-fixture', **metadata}))
        return path

    def test_dedicated_agent_binds_every_command_to_its_app_identity(self):
        bodies = []
        with local_server(bodies=bodies) as (port, _), tempfile.TemporaryDirectory() as tmp:
            control = mcp.LocalControl(self.control_file(tmp, port, bundle='app.taiga.browser.agent'),
                                       required_bundle='app.taiga.browser.agent')
            control.command('open', {'url': 'http://example.test/'})
            control.command('tabs', {})
        self.assertEqual(bodies, [
            {'action': 'open', 'url': 'http://example.test/',
             'requiredBundle': 'app.taiga.browser.agent'},
            {'action': 'tabs', 'requiredBundle': 'app.taiga.browser.agent'},
        ])

    def test_agent_refuses_a_normal_or_older_control_file_before_connecting(self):
        with local_server() as (port, requests), tempfile.TemporaryDirectory() as tmp:
            for metadata in ({}, {'bundle': 'app.taiga.browser'}):
                with self.assertRaisesRegex(RuntimeError, 'TAIGA Agent'):
                    mcp.LocalControl(self.control_file(tmp, port, **metadata),
                                     required_bundle='app.taiga.browser.agent')
            self.assertEqual(requests, [])

    def test_agent_launches_only_after_a_definite_pre_send_failure(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(mcp, 'start_agent') as start:
            path = Path(tmp) / 'control.json'
            start.return_value.command.return_value = {'profile': 'agent'}
            self.assertEqual(mcp.agent_command('open', {'url': 'http://example.test'}, control=path),
                             {'profile': 'agent'})
            start.assert_called_once_with(path)
            start.return_value.command.assert_called_once_with('open', {'url': 'http://example.test'})

    def test_agent_does_not_replay_after_an_uncertain_request(self):
        with patch.object(mcp, 'command', side_effect=ConnectionResetError()), patch.object(mcp, 'start_agent') as start:
            with self.assertRaises(ConnectionResetError):
                mcp.agent_command('open', {'url': 'http://example.test'}, control=mcp.AGENT_CONTROL)
            start.assert_not_called()

    def test_proxy_never_receives_the_local_bearer(self):
        with local_server() as (port, browser), local_server() as (proxy, leaked), tempfile.TemporaryDirectory() as tmp:
            with patch.object(mcp, 'CONTROL', self.control_file(tmp, port)), patch.dict(
                os.environ, {'http_proxy': f'http://127.0.0.1:{proxy}', 'no_proxy': ''}, clear=True
            ):
                self.assertEqual(mcp.command('status', {}), 'fixture')
            self.assertEqual(leaked, [])
            self.assertEqual(browser, [('/command', 'Bearer owned-fixture')])

    def test_redirect_is_rejected_without_contacting_its_destination(self):
        with local_server() as (target, redirected), local_server(
            302, f'http://127.0.0.1:{target}/elsewhere'
        ) as (port, browser), tempfile.TemporaryDirectory() as tmp:
            with patch.object(mcp, 'CONTROL', self.control_file(tmp, port)), patch.dict(
                os.environ, {'no_proxy': '*'}, clear=True
            ):
                with self.assertRaisesRegex(RuntimeError, 'HTTP 302'):
                    mcp.command('status', {})
            self.assertEqual(redirected, [])
            self.assertEqual(browser, [('/command', 'Bearer owned-fixture')])


class MCPTests(unittest.TestCase):
 def test_new_tab_clock(self):
  settings = next(t for t in mcp.TOOLS if t['name'] == 'taiga_settings')
  clock = settings['inputSchema']['properties']['clock']
  self.assertFalse(clock['additionalProperties'])
  self.assertEqual(clock['properties']['font']['enum'], ['system', 'rounded', 'serif', 'monospaced'])
  self.assertEqual(clock['properties']['width']['maximum'], 150)
  self.assertEqual(clock['properties']['transparency']['maximum'], 100)
  props = settings['inputSchema']['properties']
  self.assertEqual(props['startPageFrost']['maximum'], 100)
  self.assertEqual(props['clockUsesPageFrost']['type'], 'boolean')
  self.assertEqual(props['wallpaperSeason']['enum'], ['automatic', 'spring', 'summer', 'autumn', 'winter'])
  self.assertEqual(len(props['wallpaperPreset']['enum']), 9)
  self.assertEqual(clock['properties']['glass']['minimum'], 0)

 def test_browser_themes(self):
  settings = next(t for t in mcp.TOOLS if t['name'] == 'taiga_settings')
  themes = settings['inputSchema']['properties']['theme']['enum']
  self.assertEqual(themes[:3], ['system', 'light', 'dark'])
  hues = {'blue', 'turquoise', 'green', 'yellow', 'orange', 'coral', 'purple'}
  self.assertEqual(len(themes), 31)
  for style in ('pastel', 'bright', 'solid', 'contrast'):
   self.assertEqual({name.split('-', 1)[1] for name in themes if name.startswith(style + '-')}, hues)

 def test_tab_wrap_setting_and_explicit_import_sources(self):
  tools = {item['name']: item for item in mcp.TOOLS}
  setting = tools['taiga_settings']['inputSchema']['properties']['tabWrapMode']
  self.assertEqual(setting['enum'], ['expand', 'compact'])
  self.assertEqual(tools['taiga_settings']['inputSchema']['properties']['blurPanels']['type'], 'boolean')
  for name in ['taiga_migration', 'taiga_site_zoom', 'taiga_start_tiles']:
   self.assertNotIn('yandex', json.dumps(tools[name]).lower())
   self.assertIn('path', tools[name]['inputSchema']['properties'])

 def test_read_only_evaluate_uses_guarded_protocol_on_the_exact_tab(self):
  tool = next(t for t in mcp.TOOLS if t['name'] == 'taiga_evaluate')
  self.assertEqual(tool['inputSchema']['properties'].get('readOnly', {}).get('type'), 'boolean')
  with patch.object(mcp, 'command', return_value={'result': {'value': 'owned title'}}) as command:
   result = mcp.dispatch({'method': 'tools/call', 'params': {'name': 'taiga_evaluate',
       'arguments': {'tab': 'owned', 'expression': 'document.title', 'readOnly': True}}})
   self.assertEqual(json.loads(result['content'][0]['text']), 'owned title')
   command.assert_called_once_with('cdp', {'tab': 'owned', 'method': 'Runtime.evaluate', 'params': {
       'expression': 'document.title', 'returnByValue': True, 'awaitPromise': True,
       'throwOnSideEffect': True, 'userGesture': False}})

 def test_guarded_evaluate_reports_side_effect_rejection_without_retrying(self):
  error = {'exceptionDetails': {'text': 'Possible side-effect in debug-evaluate'}}
  with patch.object(mcp, 'command', return_value=error) as command:
   result = mcp.dispatch({'method': 'tools/call', 'params': {'name': 'taiga_evaluate',
       'arguments': {'expression': 'window.changed = true', 'readOnly': True}}})
   self.assertTrue(result.get('isError'))
   self.assertIn('Possible side-effect', result['content'][0]['text'])
   self.assertEqual(command.call_count, 1)

 def test_invalid_read_only_flag_never_reaches_the_browser(self):
  with patch.object(mcp, 'command') as command:
   result = mcp.dispatch({'method': 'tools/call', 'params': {'name': 'taiga_evaluate',
       'arguments': {'expression': 'document.title', 'readOnly': 1}}})
   self.assertTrue(result.get('isError'))
   command.assert_not_called()

 def test_tab_arrangement_schema_preserves_default_list_and_exposes_typed_operations(self):
  tool = next(t for t in mcp.TOOLS if t['name'] == 'taiga_tabs')
  schema = tool['inputSchema']; props = schema['properties']
  self.assertEqual(schema['required'], [])
  self.assertEqual(props['operation']['enum'], ['list', 'pin', 'move'])
  self.assertEqual(props['pinned']['type'], 'boolean')
  self.assertEqual(props['index']['type'], 'integer')
  self.assertEqual(props['index']['minimum'], 0)
  self.assertEqual(props['tab']['type'], 'string')

 def test_legacy_read_only_list_cannot_acknowledge_a_mutation(self):
  with patch.object(mcp, 'command', return_value=[{'id': 'owned', 'pinned': True}]):
   result = mcp.dispatch({'method': 'tools/call', 'params': {'name': 'taiga_tabs', 'arguments': {'operation': 'pin', 'tab': 'owned', 'pinned': True}}})
  self.assertTrue(result.get('isError'), 'Legacy read-only response was reported as mutation success')

 def test_default_tab_list_remains_a_successful_array(self):
  with patch.object(mcp, 'command', return_value=[{'id': 'owned'}]):
   result = mcp.dispatch({'method': 'tools/call', 'params': {'name': 'taiga_tabs', 'arguments': {}}})
  self.assertNotIn('isError', result)

 def test_mutation_requires_the_requested_operation_and_target_acknowledgement(self):
  for response in [{'operation': 'list', 'tab': 'owned'}, {'operation': 'move', 'tab': 'other'}]:
   with self.subTest(response=response), patch.object(mcp, 'command', return_value=response):
    result = mcp.dispatch({'method': 'tools/call', 'params': {'name': 'taiga_tabs', 'arguments': {'operation': 'move', 'tab': 'owned', 'index': 0}}})
    self.assertTrue(result.get('isError'))

 def test_confirmed_idempotent_pin_and_group_clamped_move_are_forwarded(self):
  requests = [{'operation': 'pin', 'tab': 'owned', 'pinned': False}, {'operation': 'move', 'tab': 'owned', 'index': 0}]
  for arguments in requests:
   response = {'operation': arguments['operation'], 'tab': 'owned', 'pinned': False, 'index': 1, 'changed': False,
               'tabs': [{'id': 'pinned', 'pinned': True, 'index': 0}, {'id': 'owned', 'pinned': False, 'index': 1}]}
   with self.subTest(arguments=arguments), patch.object(mcp, 'command', return_value=response) as command:
    result = mcp.dispatch({'method': 'tools/call', 'params': {'name': 'taiga_tabs', 'arguments': arguments}})
    self.assertNotIn('isError', result)
    self.assertEqual(json.loads(result['content'][0]['text']), response)
    command.assert_called_once_with('tabs', arguments)

 def test_invalid_mutation_arguments_are_rejected_before_local_browser_access(self):
  requests = [{'operation': 'pin', 'pinned': True}, {'operation': 'pin', 'tab': 'owned', 'pinned': 1},
              {'operation': 'move', 'tab': 'owned', 'index': True}, {'operation': 'move', 'tab': 'owned', 'index': 1.5},
              {'operation': 'move', 'tab': 'owned', 'index': -1}, {'operation': 'erase', 'tab': 'owned'}]
  for arguments in requests:
   with self.subTest(arguments=arguments), patch.object(mcp, 'command') as command:
    result = mcp.dispatch({'method': 'tools/call', 'params': {'name': 'taiga_tabs', 'arguments': arguments}})
    self.assertTrue(result.get('isError'))
    command.assert_not_called()

 def test_selective_tab_import_cannot_dispatch_to_legacy_browser(self):
  arguments = {'operation': 'import_tabs', 'previewID': 'preview', 'tabIDs': ['chosen']}
  status = {'pending': {'previewID': 'preview', 'items': [{'id': 'chosen'}]}}
  with patch.object(mcp, 'command', return_value=status) as command:
   result = mcp.dispatch({'method': 'tools/call', 'params': {'name': 'taiga_migration', 'arguments': arguments}})
  self.assertTrue(result.get('isError'))
  command.assert_called_once_with('migration', {'operation': 'status'})

 def test_selective_tab_import_dispatches_after_confirming_preview_support(self):
  arguments = {'operation': 'import_tabs', 'previewID': 'preview', 'tabIDs': ['chosen']}
  status = {'pending': {'previewID': 'preview', 'items': [{'id': 'chosen', 'available': True}]}}
  with patch.object(mcp, 'command', side_effect=[status, {'added': 1}]) as command:
   result = mcp.dispatch({'method': 'tools/call', 'params': {'name': 'taiga_migration', 'arguments': arguments}})
  self.assertNotIn('isError', result)
  self.assertEqual(command.call_args_list[-1].args, ('migration', arguments))


if __name__ == '__main__':
 unittest.main()
