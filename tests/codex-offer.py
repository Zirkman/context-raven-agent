"""Exercise the plugin over MCP stdio. The existing suite stubs the macOS opener."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import select
import shutil
import subprocess
import tempfile
from time import monotonic, sleep

if not os.environ.get('OPENER_LOG'):
    raise SystemExit('Run tests/codex-offer.py through sh tests/run.sh (OPENER_LOG and the opener stub are required).')

repo = Path(__file__).resolve().parents[1]
offer_dir = repo / 'plugins/context-raven/codex-offer'
server = offer_dir / 'server.pl'
log = Path(os.environ['OPENER_LOG']).resolve()
if shutil.which('open') != str(log.parent / 'bin/open'):
    raise SystemExit('The opener stub from tests/run.sh must be first on PATH.')

before = log.read_bytes() if log.exists() else b''


def send_request(proc, request_id, method, params):
    line = json.dumps(dict(jsonrpc='2.0', id=request_id, method=method, params=params))
    proc.stdin.write((line + '\n').encode())


def read_reply(proc, request_id, timeout=15):
    assert select.select([proc.stdout], [], [], timeout)[0], f'No reply within {timeout}s for request {request_id}'
    reply = json.loads(proc.stdout.readline())
    assert reply['jsonrpc'] == '2.0' and reply['id'] == request_id, reply
    return reply


def read_result(proc, request_id, timeout=15):
    reply = read_reply(proc, request_id, timeout)
    assert 'result' in reply, reply
    return reply['result']


@contextmanager
def connection(client=None, **env):
    env = {**os.environ, **env}
    env.pop('CONTEXT_RAVEN_SEEN_CLIENT', None)
    if client is not None:
        env['CONTEXT_RAVEN_SEEN_CLIENT'] = client
    with subprocess.Popen(
        ['/usr/bin/perl', str(server)], cwd=offer_dir, stdin=subprocess.PIPE,
        stdout=subprocess.PIPE, bufsize=0, env=env,
    ) as proc:
        def call(method, params):
            send_request(proc, 1, method, params)
            return read_result(proc, 1)

        def tool(name, **args):
            return call('tools/call', dict(name=name, arguments=args))

        try:
            yield proc, call, tool
        finally:
            proc.stdin.close()


def cwd_of(pid):
    fields = subprocess.check_output(['/usr/sbin/lsof', '-a', '-p', str(pid), '-d', 'cwd', '-Fn'], text=True)
    cwd, = (field[1:] for field in fields.splitlines() if field.startswith('n'))
    return Path(cwd)


def error(result, retry, text, **details):
    assert result['isError'] is True, result
    assert result['structuredContent'] == {'retry': retry, **details}, result
    assert result['content'] == [{'type': 'text', 'text': text}], result


def check_offer_content(reply):
    assert reply['content'] == [{'type': 'text', 'text': 'Markdown offered.'}], reply


def check_antigravity_offer(reply, labels, **texts):
    check_offer_content(reply)
    card = {'offerId': reply['_meta']['offerId'], 'labels': labels, **texts}
    if len(labels) == 1:
        card['label'] = labels[0]
    assert reply.get('structuredContent') == card, reply


expired = 'This offer has expired. Ask for the files again.'
moved = 'The file was moved or deleted. Ask for it again.'
bad_index_text = 'This selection is unavailable. Ask for the files again.'
handoff_failed = 'Could not open the file in Context Raven. Check that the app is installed, then try again.'
still_opening = 'Context Raven is still opening the file. Wait a moment.'
opened_result = {'content': [{'type': 'text', 'text': 'Opened.'}], 'isError': False}
with tempfile.TemporaryDirectory() as temp:
    folder = Path(temp).resolve()
    trace = folder / 'handoff'
    with connection(
        RAVEN_TEST_HANDOFF_LOG=str(trace), RAVEN_TEST_HANDOFF_FAIL='0',
        client='fixture-other',
    ) as (proc, call, tool):
        def offer(path, **texts):
            return tool('offer_markdown', path=str(path), label='Návrh textu', **texts)

        assert call('initialize', {'protocolVersion': '2025-11-25'})['capabilities']['tools'] == {}
        create, opener, dismiss, status_tool = call('tools/list', {})['tools']
        assert opener['_meta']['ui']['visibility'] == dismiss['_meta']['ui']['visibility'] == ['app']
        assert create['inputSchema']['properties']['files']['maxItems'] == 12
        send_request(proc, 2, 'tools/call', {'name': 'unregistered', 'arguments': {}})
        unknown = read_reply(proc, 2)
        assert unknown == {'jsonrpc': '2.0', 'id': 2, 'error': {'code': -32602, 'message': 'Unknown tool'}}, unknown
        uri = create['_meta']['ui']['resourceUri']
        resource, = call('resources/read', {'uri': uri})['contents']
        assert status_tool['name'] == 'offer_status' and status_tool['annotations']['readOnlyHint']
        assert resource['uri'] == uri and '<html lang="en">' in resource['text']
        assert '<title>Markdown offer</title>' in resource['text']
        target, second = folder / 'Prvý návrh.md', folder / 'Ďalší návrh.md'
        for f in (target, second):
            f.write_text('non-public test body')
        reply = offer(target)
        assert not reply['isError'] and reply['_meta']['label'] == 'Návrh textu'
        check_offer_content(reply)
        assert 'structuredContent' not in reply, reply
        assert str(target) not in str(reply) and 'non-public test body' not in str(reply)
        assert {'heading', 'hide'}.isdisjoint(reply['_meta'])
        localized = offer(target, heading='  Pozri:\n návrh  ', hide='  Teraz\t skryť  ')['_meta']
        assert (localized['heading'], localized['hide']) == ('Pozri: návrh', 'Teraz skryť')
        assert {'heading', 'hide'}.isdisjoint(offer(target, heading='', hide=' \t\n\ufeff ')['_meta'])
        for value in (5, True, None):
            fallback = offer(target, heading=value)
            assert not fallback['isError'] and 'heading' not in fallback['_meta'], (value, fallback)
        for field in ('heading', 'hide'):
            for character, limit in (('ž', 30), ('🙂', 15)):
                assert offer(target, **{field: '  ' + character * limit + '\t'})['_meta'][field] == character * limit
                too_long = offer(target, **{field: character * (limit + 1)})
                assert too_long['isError'], f'{field} accepted more than 30 UTF-16 code units'
                assert field in too_long['content'][0]['text']
        token = reply['_meta']['offerId']
        other = offer(second)['_meta']['offerId']
        assert token != other
        for _ in range(12):
            offer(second)
        assert offer(folder / 'missing.md')['isError']
        assert offer(folder)['isError']
        alias = folder / 'alias.md'
        alias.symlink_to(folder / 'other.txt')
        alias.resolve().write_text('plain text')
        assert offer(alias)['isError']
        error(tool('open_offer', id=token, path=str(second)), False, bad_index_text)
        error(tool('open_offer', id='wrong'), False, expired, expired=True)
        error(call('tools/call', {'name': 'open_offer', 'arguments': []}), False, bad_index_text)
        assert tool('offer_status', id='wrong')['structuredContent'] == {'expired': True}
        assert not tool('dismiss_offer', id='wrong')['isError']
        assert tool('offer_status', id='wrong')['structuredContent'] == {'expired': True}
        assert (log.read_bytes() if log.exists() else b'') == before
        assert cwd_of(proc.pid) == offer_dir
        assert tool('open_offer', id=token) == opened_result
        assert cwd_of(proc.pid) == offer_dir, 'The server moved into the file folder'
        assert log.read_bytes()[len(before):].decode().splitlines() == ['open','-a','Context Raven',str(target)]
        assert trace.read_text().splitlines() == ['codex', str(folder), 'non-public test body']
        assert tool('open_offer', id=other) == opened_result
        replacement_id = offer(target)['_meta']['offerId']
        replacement = folder / 'replacement.tmp'
        replacement.write_text('replacement test body')
        replacement.replace(target)
        assert tool('open_offer', id=replacement_id) == opened_result, 'A regular file replaced by rename must still open'
        assert trace.read_text().splitlines()[-3:] == ['codex', str(folder), 'replacement test body']
        opened = log.read_bytes()[len(before):].decode().splitlines()
        assert opened == ['open','-a','Context Raven',str(target),
                          'open','-a','Context Raven',str(second),
                          'open','-a','Context Raven',str(target)]
        assert not tool('dismiss_offer', id=token)['isError']
        assert tool('offer_status', id=token)['structuredContent'] == {'dismissed': True}
        error(tool('open_offer', id=token), False, expired, expired=True)
        assert tool('open_offer', id=other) == opened_result
        assert log.read_bytes()[len(before):].decode().splitlines() == opened, 'A completed offer handed off twice'
        third = folder / 'Záver skúšky.md'
        third.write_text('third body')
        paths = [target, second, third]
        entries = [dict(path=str(path), label=path.stem) for path in paths]
        duplicate_label = dict(path=str(third), label='  ' + target.stem + '  ')
        assert tool('offer_markdown', files=[entries[0], duplicate_label])['isError']
        assert tool('offer_markdown', files=[])['isError']
        assert tool('offer_markdown', files=entries, path=str(second))['isError']
        assert tool('offer_markdown', files=entries + [dict(path='/missing.md', label='Missing')])['isError']
        many = []
        for index in range(13):
            path = folder / f'File {index}.md'
            path.touch()
            many.append(dict(path=str(path), label=path.stem))
        accepted = tool('offer_markdown', files=many[:12])
        assert not accepted['isError'] and accepted['_meta']['labels'] == [entry['label'] for entry in many[:12]]
        rejected = tool('offer_markdown', files=many)
        assert rejected['isError'], 'An offer accepted 13 files'
        mark = len(log.read_bytes())
        group = tool('offer_markdown', files=entries, heading='Dokumenty:', hide='Skryť')
        assert not group['isError']
        assert group['_meta']['labels'] == [path.stem for path in paths]
        assert (group['_meta']['heading'], group['_meta']['hide']) == ('Dokumenty:', 'Skryť')
        group_id = group['_meta']['offerId']
        error(tool('open_offer', id=group_id), False, bad_index_text)
        for bad_index in (-1, 3, None, 1.5):
            error(tool('open_offer', id=group_id, index=bad_index), False, bad_index_text)
        assert len(log.read_bytes()) == mark
        assert tool('offer_status', id=group_id)['structuredContent']['opened'] == []
        for index in (2, 0, 1, 2):
            assert tool('open_offer', id=group_id, index=index) == opened_result
            if index == 0:
                assert sorted(tool('offer_status', id=group_id)['structuredContent']['opened']) == [0, 2]
        assert log.read_bytes()[mark:].decode().splitlines() == [
            item for index in (2, 0, 1) for item in ('open', '-a', 'Context Raven', str(paths[index]))]
        assert not tool('dismiss_offer', id=group_id)['isError']
        for index in range(3):
            error(tool('open_offer', id=group_id, index=index), False, expired, expired=True)
        assert tool('open_offer', id=other) == opened_result
        markdown = folder / 'Full extension.MARKDOWN'
        markdown.write_text('Markdown body')
        markdown_offer = offer(markdown)
        assert not markdown_offer['isError'], markdown_offer
        assert not tool('open_offer', id=markdown_offer['_meta']['offerId'])['isError']
        assert log.read_bytes().decode().splitlines()[-4:] == ['open', '-a', 'Context Raven', str(markdown)]

        nested = folder / 'nested'
        nested.mkdir()
        nested_file = nested / 'document.md'
        nested_file.write_text('nested test body')
        nested_id = offer(nested_file)['_meta']['offerId']
        unopened_id = offer(second)['_meta']['offerId']
        mark = len(log.read_bytes())
        second.rename(folder / 'moved.md')
        error(tool('open_offer', id=unopened_id), False, moved)
        moved_folder = folder / 'moved-folder'
        nested.rename(moved_folder)
        second.symlink_to(target)
        nested.symlink_to(moved_folder, target_is_directory=True)
        link_results = [tool('open_offer', id=offer_id) for offer_id in (unopened_id, nested_id)]
        assert [reply['isError'] for reply in link_results] == [True, True], link_results
        for reply in link_results:
            error(reply, False, moved)
        assert len(log.read_bytes()) == mark

    for client, expected in ((None, 'codex'), ('codex', 'codex'), ('antigravity', 'antigravity')):
        client_trace = folder / f'handoff-{client}'
        with connection(client=client, RAVEN_TEST_HANDOFF_LOG=str(client_trace)) as (_, _, tool):
            reply = tool('offer_markdown', path=str(target), label='Draft', heading='Pozri:', hide='Skryť')
            assert tool('open_offer', id=reply['_meta']['offerId']) == opened_result
            recorded = client_trace.read_text().splitlines()
            assert recorded == [expected, str(folder), 'replacement test body'], (client, recorded)
            if client == 'antigravity':
                check_antigravity_offer(reply, ['Draft'], heading='Pozri:', hide='Skryť')
                files = [{'path': str(path), 'label': path.stem} for path in (target, markdown)]
                group = tool('offer_markdown', files=files)
                check_antigravity_offer(group, [target.stem, markdown.stem])
            else:
                check_offer_content(reply)
                assert 'structuredContent' not in reply, reply

    with connection(RAVEN_TEST_HANDOFF_FAIL='1') as (_, _, tool):
        mark = len(log.read_bytes())
        failed_id = tool('offer_markdown', path=str(target), label='Draft')['_meta']['offerId']
        error(tool('open_offer', id=failed_id), True, handoff_failed)
        assert tool('offer_status', id=failed_id)['structuredContent'] == {'opened': []}
        assert log.read_bytes()[mark:].decode().splitlines() == ['open', '-a', 'Context Raven', str(target)]
    # Stdout is the JSON-RPC channel: what the opener prints must not reach it.
    with connection(RAVEN_TEST_HANDOFF_NOISE='1') as (_, _, tool):
        noisy_id = tool('offer_markdown', path=str(target), label='Draft')['_meta']['offerId']
        assert tool('open_offer', id=noisy_id) == opened_result
        assert tool('offer_status', id=noisy_id)['structuredContent'] == {'opened': [0]}

    with connection(RAVEN_TEST_HANDOFF_READ_STDIN='1') as (proc, _, tool):
        reading_id = tool('offer_markdown', path=str(target), label='Draft')['_meta']['offerId']
        send_request(proc, 2, 'tools/call', dict(name='open_offer', arguments={'id': reading_id}))
        # Leave the request pipe open and empty while the child tries to read.
        assert read_result(proc, 2, timeout=3) == opened_result

    # open.sh records Git activity after the server checks the path and before it checks the file.
    vanishing = folder / 'Vanishing.md'
    vanishing.touch()
    fixtures = folder / 'bin'
    fixtures.mkdir()
    git = fixtures / 'git'
    git.write_text('#!/bin/sh\n[ -f "$RAVEN_TEST_VANISHING" ] && /bin/rm -- "$RAVEN_TEST_VANISHING"\nexit 1\n')
    git.chmod(0o755)
    with connection(PATH=f'{fixtures}:{os.environ["PATH"]}', RAVEN_TEST_VANISHING=str(vanishing)) as (_, _, tool):
        mark = len(log.read_bytes())
        vanishing_id = tool('offer_markdown', path=str(vanishing), label='Draft')['_meta']['offerId']
        assert vanishing.is_file()
        error(tool('open_offer', id=vanishing_id), False, moved)
        assert not vanishing.exists() and len(log.read_bytes()) == mark
        assert tool('offer_status', id=vanishing_id)['structuredContent'] == {'opened': []}
        vanishing.touch()
        error(tool('open_offer', id=vanishing_id), False, moved)
        assert vanishing.is_file(), 'The opener retried a terminal exit'

    # Keep the child running through the retry check even if the test process is briefly descheduled.
    release = folder / 'release-opener'
    with connection(RAVEN_TEST_HANDOFF_SLEEP='12', RAVEN_TEST_HANDOFF_RELEASE=str(release)) as (proc, _, tool):
        mark = len(log.read_bytes())
        expected_handoff = ['open', '-a', 'Context Raven', str(target)]
        slow_id = tool('offer_markdown', path=str(target), label='Draft')['_meta']['offerId']
        start = monotonic()
        try:
            send_request(proc, 2, 'tools/call', dict(name='open_offer', arguments={'id': slow_id}))
            send_request(proc, 3, 'ping', {})
            reply = read_result(proc, 2, timeout=10.5)
            elapsed = monotonic() - start
            assert elapsed <= 10.5, f'The 12s opener delayed the reply by {elapsed:.3f}s'
            error(reply, True, still_opening, opening=True)
            assert read_result(proc, 3, timeout=1) == {}
            assert tool('offer_status', id=slow_id)['structuredContent'] == {'opened': []}
            error(tool('open_offer', id=slow_id), True, still_opening, opening=True)
            assert log.read_bytes()[mark:].decode().splitlines() == expected_handoff, 'The running opener received a second handoff'
        finally:
            release.touch()
        deadline = monotonic() + 5
        while tool('offer_status', id=slow_id)['structuredContent']['opened'] != [0]:
            assert monotonic() < deadline, 'The late success did not mark the index opened'
            sleep(0.05)
        assert tool('open_offer', id=slow_id) == opened_result
        assert log.read_bytes()[mark:].decode().splitlines() == expected_handoff
print('PASS Codex Markdown server: local offers, path checks, handoff and retry state')
