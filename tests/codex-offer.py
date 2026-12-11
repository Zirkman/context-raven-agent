"""Exercise the plugin over MCP stdio. The existing suite stubs the macOS opener."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

repo = Path(__file__).resolve().parents[1]
server = repo / 'plugins/context-raven/codex-offer/server.pl'
log = Path(os.environ['OPENER_LOG'])
before = log.read_bytes() if log.exists() else b''
with tempfile.TemporaryDirectory() as temp, subprocess.Popen(
    ['/usr/bin/perl', str(server)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True
) as proc:
    def call(method, params):
        proc.stdin.write(json.dumps(dict(jsonrpc='2.0', id=1, method=method, params=params)) + '\n')
        proc.stdin.flush()
        return json.loads(proc.stdout.readline())['result']

    def tool(name, **args):
        return call('tools/call', dict(name=name, arguments=args))

    def offer(path):
        return tool('offer_markdown', path=str(path), label='Návrh textu')

    try:
        assert call('initialize', {'protocolVersion': '2025-11-25'})['capabilities']['tools'] == {}
        create, opener, dismiss, status_tool = call('tools/list', {})['tools']
        assert opener['_meta']['ui']['visibility'] == dismiss['_meta']['ui']['visibility'] == ['app']
        uri = create['_meta']['ui']['resourceUri']
        resource, = call('resources/read', {'uri': uri})['contents']
        assert status_tool['name'] == 'offer_status' and status_tool['annotations']['readOnlyHint']
        assert resource['uri'] == uri and 'Skryť' in resource['text']
        folder = Path(temp).resolve()
        target, second = folder / 'Prvý návrh.md', folder / 'Ďalší návrh.md'
        for f in (target, second):
            f.write_text('non-public test body')
        reply = offer(target)
        assert not reply['isError'] and reply['_meta']['label'] == 'Návrh textu'
        assert str(target) not in str(reply) and 'non-public test body' not in str(reply)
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
        assert tool('open_offer', id=token, path=str(second))['isError']
        assert tool('open_offer', id='wrong')['isError']
        assert (log.read_bytes() if log.exists() else b'') == before
        assert not tool('open_offer', id=token)['isError']
        assert log.read_bytes()[len(before):].decode().splitlines() == ['open','-a','Context Raven',str(target)]
        assert not tool('open_offer', id=other)['isError']
        assert not tool('open_offer', id=token)['isError']
        opened = log.read_bytes()[len(before):].decode().splitlines()
        assert opened == ['open','-a','Context Raven',str(target),
                          'open','-a','Context Raven',str(second),
                          'open','-a','Context Raven',str(target)]
        assert not tool('dismiss_offer', id=token)['isError']
        assert tool('open_offer', id=token)['isError']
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
        group = tool('offer_markdown', files=entries)
        assert not group['isError']
        assert group['_meta']['labels'] == [path.stem for path in paths]
        group_id = group['_meta']['offerId']
        assert tool('open_offer', id=group_id)['isError']
        for bad_index in (-1, 3, None, 1.5):
            assert tool('open_offer', id=group_id, index=bad_index)['isError']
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
            assert tool('open_offer', id=group_id, index=index)['isError']
        assert not tool('open_offer', id=other)['isError']
        second.rename(folder / 'moved.md')
        second.symlink_to(target)
        assert tool('open_offer', id=other)['isError']
    finally:
        proc.stdin.close()
print('PASS local Markdown offer, binding, repeated opens and file replacement')
