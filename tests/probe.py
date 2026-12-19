"""Regression tests for the local synthetic MCP probe, with no external packages."""
import json
from pathlib import Path
import subprocess
import unittest

PROBE = Path(__file__).resolve().parents[1]/".build/smart-researcher-probe"


def request(method, **params):
    return {"jsonrpc":"2.0","id":1,"method":method,"params":params}


def exchange(*requests):
    payload = "".join((msg if isinstance(msg,str) else json.dumps(msg))+"\n" for msg in requests)
    result = subprocess.run([PROBE],input=payload,capture_output=True,text=True,timeout=10,check=True)
    return [json.loads(line) for line in result.stdout.splitlines()]


def tool(name, **args):
    return request('tools/call',name=name,arguments=args)


def output(reply):
    result=reply["result"]
    if result["isError"]:
        raise AssertionError(result)
    return json.loads(result["content"][0]["text"])


class Protocol(unittest.TestCase):
    def test_lifecycle(self):
        init, catalog, ping = exchange(request('initialize',protocolVersion='2025-06-18'),
            {'jsonrpc':'2.0','method':'notifications/initialized'},request('tools/list'),request('ping'))
        self.assertEqual(init['result']['protocolVersion'], '2025-06-18')
        tools=catalog['result']['tools']
        self.assertEqual({t['name'] for t in tools}, {'search_library','read_passage','verify_quote'})
        self.assertTrue(all(t["annotations"]["readOnlyHint"] for t in tools))
        self.assertEqual(ping['result'],{})

    def test_errors_do_not_break_stream(self):
        invalid, unknown, ping = exchange('{oops',request('resources/read'),request('ping'))
        self.assertEqual(invalid['error']['code'],-32700)
        self.assertEqual(unknown['error']['code'],-32601)
        self.assertEqual(ping['result'],{})

    def test_only_known_documents_and_typed_inputs(self):
        requests = [tool('read_passage',source_id='../../file',page=1),tool('unknown'),
                    tool('read_passage',source_id='reed',page=1,path='/tmp'),
                    tool('search_library',query=''),tool('search_library',query='x'*161),
                    tool('verify_quote',source_id='fern',text='   ')]
        requests += [tool('read_passage',source_id='reed',page=p) for p in (0,3,-1,True,1.5,'1',None)]
        replies=exchange(*requests)
        self.assertEqual(len(replies),len(requests))
        self.assertTrue(all(r['result']['isError'] for r in replies))

    def test_coverage_and_receipts(self):
        for key, expected in [('Psalm 23',2),('SHEPHERD',2),('soil',1),('missing',0)]:
            data=output(exchange(tool('search_library',query=key))[0])
            self.assertEqual(data['documents_searched'],3)
            self.assertEqual(len(data['matches']),expected)
        query=tool('read_passage',source_id='fern',page=2)
        a,b=map(output,exchange(query,query))
        self.assertNotEqual(a['receipt'],b['receipt'])
        self.assertEqual(a['text'],b['text'])
        self.assertEqual(a['pdf_page'],2)

    def test_quote_boundaries(self):
        replies = exchange(*(tool('verify_quote',source_id=key,text=quote) for key,quote in
            [('reed','daily provision'),('ash','daily provision'),('reed','Daily provision')]))
        self.assertEqual([output(r)['pdf_pages'] for r in replies],[[2],[],[]])


if __name__ == '__main__':
    unittest.main(verbosity=2)
