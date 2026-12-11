"""Exercise the plugin over MCP stdio. The existing suite stubs the macOS opener."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

if not os.environ.get('OPENER_LOG'):
    raise SystemExit('Run tests/codex-offer.py through sh tests/run.sh (OPENER_LOG and the opener stub are required).')

repo = Path(__file__).resolve().parents[1]
offer_dir = repo / 'plugins/context-raven/codex-offer'
server = offer_dir / 'server.pl'
log = Path(os.environ['OPENER_LOG']).resolve()
if shutil.which('open') != str(log.parent / 'bin/open'):
    raise SystemExit('The opener stub from tests/run.sh must be first on PATH.')

before = log.read_bytes() if log.exists() else b''
manifest = json.loads((offer_dir / 'mcp.json').read_text())
assert manifest['mcpServers']['raven_local']['enabled'] is False


@contextmanager
def connection(**env):
    with subprocess.Popen(
        ['/usr/bin/perl', str(server)], cwd=offer_dir, stdin=subprocess.PIPE,
        stdout=subprocess.PIPE, text=True, env={**os.environ, **env},
    ) as proc:
        def call(method, params):
            proc.stdin.write(json.dumps(dict(jsonrpc='2.0', id=1, method=method, params=params)) + '\n')
            proc.stdin.flush()
            return json.loads(proc.stdout.readline())['result']

        def tool(name, **args):
            return call('tools/call', dict(name=name, arguments=args))

        try:
            yield proc.pid, call, tool
        finally:
            proc.stdin.close()


def cwd_of(pid):
    fields = subprocess.check_output(['/usr/sbin/lsof', '-a', '-p', str(pid), '-d', 'cwd', '-Fn'], text=True)
    cwd, = (field[1:] for field in fields.splitlines() if field.startswith('n'))
    return Path(cwd)


def error(result, retry, text):
    assert result['isError'] is True, result
    assert result['structuredContent'] == {'retry': retry}, result
    assert result['content'] == [{'type': 'text', 'text': text}], result


expired = 'This offer has expired. Ask for the files again.'
moved = 'The file was moved or deleted. Ask for it again.'
bad_index_text = 'This selection is unavailable. Ask for the files again.'
handoff_failed = 'Could not open the file in Context Raven. Check that the app is installed, then try again.'
with tempfile.TemporaryDirectory() as temp:
    folder = Path(temp).resolve()
    trace = folder / 'handoff'
    with connection(
        RAVEN_TEST_HANDOFF_LOG=str(trace), RAVEN_TEST_HANDOFF_FAIL='0',
        CONTEXT_RAVEN_SEEN_CLIENT='fixture-other',
    ) as (pid, call, tool):
        def offer(path, **texts):
            return tool('offer_markdown', path=str(path), label='Návrh textu', **texts)

        assert call('initialize', {'protocolVersion': '2025-11-25'})['capabilities']['tools'] == {}
        create, opener, dismiss, status_tool = call('tools/list', {})['tools']
        assert opener['_meta']['ui']['visibility'] == dismiss['_meta']['ui']['visibility'] == ['app']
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
        assert str(target) not in str(reply) and 'non-public test body' not in str(reply)
        assert {'heading', 'hide'}.isdisjoint(reply['_meta'])
        localized = offer(target, heading='  Pozri:\n návrh  ', hide='  Teraz\t skryť  ')['_meta']
        assert (localized['heading'], localized['hide']) == ('Pozri: návrh', 'Teraz skryť')
        assert {'heading', 'hide'}.isdisjoint(offer(target, heading='', hide=' \t\n\ufeff ')['_meta'])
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
        error(tool('open_offer', id='wrong'), False, expired)
        error(call('tools/call', {'name': 'open_offer', 'arguments': []}), False, bad_index_text)
        assert tool('offer_status', id='wrong')['structuredContent'] == {'expired': True}
        assert not tool('dismiss_offer', id='wrong')['isError']
        assert tool('offer_status', id='wrong')['structuredContent'] == {'expired': True}
        assert (log.read_bytes() if log.exists() else b'') == before
        assert cwd_of(pid) == offer_dir
        assert not tool('open_offer', id=token)['isError']
        assert cwd_of(pid) == offer_dir, 'The server moved into the file folder'
        assert log.read_bytes()[len(before):].decode().splitlines() == ['open','-a','Context Raven',str(target)]
        assert trace.read_text().splitlines() == ['codex', str(folder), 'non-public test body']
        assert not tool('open_offer', id=other)['isError']
        replacement = folder / 'replacement.tmp'
        replacement.write_text('replacement test body')
        replacement.replace(target)
        assert not tool('open_offer', id=token)['isError'], 'A regular file replaced by rename must still open'
        assert trace.read_text().splitlines()[-3:] == ['codex', str(folder), 'replacement test body']
        opened = log.read_bytes()[len(before):].decode().splitlines()
        assert opened == ['open','-a','Context Raven',str(target),
                          'open','-a','Context Raven',str(second),
                          'open','-a','Context Raven',str(target)]
        assert not tool('dismiss_offer', id=token)['isError']
        assert tool('offer_status', id=token)['structuredContent'] == {'dismissed': True}
        error(tool('open_offer', id=token), False, expired)
        assert not tool('open_offer', id=other)['isError']
        third = folder / 'Záver skúšky.md'
        third.write_text('third body')
        paths = [target, second, third]
        entries = [dict(path=str(path), label=path.stem) for path in paths]
        duplicate_label = dict(path=str(third), label='  ' + target.stem + '  ')
        assert tool('offer_markdown', files=[entries[0], duplicate_label])['isError']
        assert tool('offer_markdown', files=[])['isError']
        assert tool('offer_markdown', files=entries, path=str(second))['isError']
        assert tool('offer_markdown', files=entries + [dict(path='/missing.md', label='Missing')])['isError']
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
            assert not tool('open_offer', id=group_id, index=index)['isError']
            if index == 0:
                assert sorted(tool('offer_status', id=group_id)['structuredContent']['opened']) == [0, 2]
        assert log.read_bytes()[mark:].decode().splitlines() == [
            item for index in (2, 0, 1, 2) for item in ('open', '-a', 'Context Raven', str(paths[index]))]
        assert not tool('dismiss_offer', id=group_id)['isError']
        for index in range(3):
            error(tool('open_offer', id=group_id, index=index), False, expired)
        assert not tool('open_offer', id=other)['isError']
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
        mark = len(log.read_bytes())
        second.rename(folder / 'moved.md')
        error(tool('open_offer', id=other), False, moved)
        moved_folder = folder / 'moved-folder'
        nested.rename(moved_folder)
        second.symlink_to(target)
        nested.symlink_to(moved_folder, target_is_directory=True)
        link_results = [tool('open_offer', id=offer_id) for offer_id in (other, nested_id)]
        assert [reply['isError'] for reply in link_results] == [True, True], link_results
        for reply in link_results:
            error(reply, False, moved)
        assert len(log.read_bytes()) == mark

    with connection(RAVEN_TEST_HANDOFF_FAIL='1') as (_, _, tool):
        mark = len(log.read_bytes())
        failed_id = tool('offer_markdown', path=str(target), label='Draft')['_meta']['offerId']
        error(tool('open_offer', id=failed_id), True, handoff_failed)
        assert tool('offer_status', id=failed_id)['structuredContent'] == {'opened': []}
        assert log.read_bytes()[mark:].decode().splitlines() == ['open', '-a', 'Context Raven', str(target)]
    # Stdout is the JSON-RPC channel: what the opener prints must not reach it.
    with connection(RAVEN_TEST_HANDOFF_NOISE='1') as (_, call, tool):
        noisy_id = tool('offer_markdown', path=str(target), label='Draft')['_meta']['offerId']
        assert tool('open_offer', id=noisy_id) == {'content': [{'type': 'text', 'text': 'Opened.'}], 'isError': False}
        assert tool('offer_status', id=noisy_id)['structuredContent'] == {'opened': [0]}
print('PASS Codex Markdown server: local offers, path checks, handoff and retry state')
