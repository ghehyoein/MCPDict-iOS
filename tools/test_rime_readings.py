import unittest

from build_rime_books import Book, glossed_headwords, han
from rime_readings import guangyun, menggu_readings, western_spelling, zhongyuan


class RimeReadingTests(unittest.TestCase):
    def test_ids_reading_is_not_assigned_to_components(self):
        self.assertEqual(han('⿱𱡘正'), ['⿱𱡘正'])
        self.assertEqual(han('⿰隺犬'), ['⿰隺犬'])
        self.assertEqual(list(glossed_headwords('怆(阴平同)⿺辶仓')), [('怆', '(阴平同)'), ('⿺辶仓', '')])
        self.assertEqual(list(glossed_headwords('茧⿰茧皮(手上老茧)')), [('茧', ''), ('⿰茧皮', '(手上老茧)')])

    def test_guangyun_dictionary_field_order(self):
        row = [str(i) for i in range(27)]
        row[7] = '（德紅切）'
        fields = guangyun(row).split('/')
        self.assertEqual(fields[:18], row[8:26])
        self.assertEqual(fields[18:], row[2:7] + ['(德紅切)'])
        with self.assertRaises(ValueError):
            guangyun(row[:-1])

    def test_historical_spelling_and_tone(self):
        row = ['', '', '', '', '入作陽', 'ʂï', 'tʻï', 'chy', 'ɽï', 'a']
        self.assertEqual(zhongyuan(row), 'ʂʅ2/tʰɿ2/tsʰj2/ɻʅ2/a2')
        self.assertEqual(western_spelling(['', 'Ø', 'é', '', '顏', '', '']), 'ê')

    def test_distinct_forms_preserve_character_and_note_order(self):
        book = Book()
        book.add('模', ['蘇'], note='甲', reading='su1')
        book.add('模', ['騷'], reading='sou1')
        book.add('模', ['蘇'], note='乙', reading='su1')
        group = book.data()[0][1][0][1][0]
        self.assertEqual(group[2], ['蘇', '騷'])
        self.assertEqual(group[3], ['甲\n乙', ''])
        self.assertEqual(list(group[6]), ['su1', 'sou1'])
        with self.assertRaises(ValueError):
            book.add('模', ['蘇'], reading='sou1')

    def test_menggu_requires_unambiguous_spelling_and_tone(self):
        groups = [['', 'ꡭꡞ', ['㑥'], [], ''], ['', 'ꡭꡞ', ['㑥', '異'], [], ''], ['', 'ꡁ', ['㑥'], [], '']]
        rows = [('㑥', 'i3', 'ꡭꡞ'), ('㑥', 'a1', 'ꡭꡞ'), ('異', 'j3', 'ꡭꡞ'), ('㑥', 'k1', 'ꡁ')]
        menggu_readings([['韻', [('去', groups)]]], rows)
        self.assertEqual(groups[0][6], ['i3'])
        self.assertTrue(all(len(g) == 6 for g in groups[1:]))
