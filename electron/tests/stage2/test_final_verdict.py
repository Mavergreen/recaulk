# platform: host-agnostic
# spec: allowed-blocks.json -- the dispatched list must agree with the verifier
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import final_verdict as final


class Verdict(unittest.TestCase):
    def setUp(self):
        self.listed = {'cap:node-keychain': 'signing'}
        self.rows = [('units', 'PASS'), ('cap:node-keychain', 'BLOCKED signing')]

    def check(self, want):
        result, unused = final.judge(('units', 'cap:node-keychain'), self.rows, self.listed)
        self.assertEqual(result, want)
        return unused

    def test_only_signed_exception(self):
        self.assertEqual(self.check('PASS WITH BLOCKS (cap:node-keychain: signing)'), [])
        self.rows[1] = ('cap:node-keychain', 'PASS')
        self.assertEqual(self.check('PASS'), ['cap:node-keychain: signing'])

    def test_cannot_change_the_list_after_dispatch(self):
        self.listed.clear()
        self.check('INCOMPLETE')
        self.listed.update({'cap:node-keychain': 'signing', 'units': 'timing'})
        self.check('INCOMPLETE')

    def test_different_reason(self):
        self.rows[1] = ('cap:node-keychain', 'BLOCKED missing')
        self.check('INCOMPLETE')

    def test_missing_duplicate_and_unexpected(self):
        self.rows.append(self.rows[0])
        self.check('INCOMPLETE')
        self.rows.pop()
        self.rows.append(('unknown', 'PASS'))
        self.check('INCOMPLETE')
        self.rows = self.rows[:1]
        self.check('INCOMPLETE')

    def test_partial_is_not_pass(self):
        self.rows[0] = ('units', 'PASS, 1 NOTRUN: cache')
        self.check('INCOMPLETE')

    def test_wrong_wins_over_missing(self):
        self.rows = [('units', 'FAIL wrong answer')]
        self.check('FAIL')


if __name__ == '__main__':
    unittest.main()
