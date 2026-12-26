#!/usr/bin/env python3
# platform: host-agnostic -- node, openssl
# spec: stand-in/electron.js -- every fixture's own flow runs to its end, and notices its protection taken out, on a
#       stand-in that is neither Electron nor WebKit. It finds slips in the fixtures. What Electron does stays unknown here
import json
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import run_fixtures as r  # noqa: E402

STAND_IN = os.path.join(HERE, 'stand-in/electron.sh')


def why(result):
    return json.dumps({n: x for g in ('fixtures', 'unprotected') for c in result[g] for n, x in result[g][c].items()
                       if x['verdict'] not in ('holds', 'noticed')}, indent=1)


class Flows(unittest.TestCase):
    def run_as(self, version, only=''):
        os.environ['STAND_IN_VERSION'] = version
        self.addCleanup(os.environ.pop, 'STAND_IN_VERSION', None)
        return r.run(r.Runner(STAND_IN, version, 30, 300), r.load('required-slugs.json'), r.load('questions.json'), only,
                     say=lambda line: None)

    def test_all(self):
        result = self.run_as('44.12.2')
        found = r.verdicts(result)
        self.assertEqual({v: found.count(v) for v in set(found)}, {'holds': 42, 'noticed': 30, 'recorded': 12}, why(result))

    def test_the_older_way_to_add_a_session_preload(self):
        for only, count in (('A1-sandboxed/browser-window-session-preload', 1), ('questions/preloads', 1)):
            result = self.run_as('28.3.3', only)
            self.assertEqual(len(r.verdicts(result)), count)
            self.assertNotIn('INCOMPLETE', r.verdicts(result), json.dumps(result))


if __name__ == '__main__':
    unittest.main()
