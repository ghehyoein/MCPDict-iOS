"""Join each rime group to the reading of its own dictionary source row."""

from collections import defaultdict
import re


def guangyun(row):
    # osfans/MCPDict tools/tables/廣韻.py. Keep the printed fanqie separate.
    if len(row) != 27:
        raise ValueError("Unexpected 廣韻 columns")
    return '/'.join(row[8:-1] + row[2:8]).translate(str.maketrans('（）［］？', '()[]?'))


def zhongyuan(row):
    # osfans/MCPDict tools/tables/中原音韻.py. Keep 入作... in the heading,
    # without the ** emphasis surrounding the dictionary's tone tokens.
    tone = {'陰': '1', '陽': '2', '上': '3', '去': '4'}[row[4][-1]]
    forms = []
    for i, text in enumerate(row[5:10]):
        text = text.replace('ɽ', 'ɻ').replace('ʻ', 'ʰ')
        text = re.sub('([ʂɻʃʒ].*?)ï', r'\1ʅ', text).replace('ï', 'ɿ')
        if i == 2:  # 薛鳳生（音位形式）
            text = re.sub('^h', 'x', text).replace('h', 'ʰ').replace('c', 'ts')
            text = text.replace('sr', 'ʂ').replace('r', 'ɻ').replace('y', 'j')
        forms.append(text + tone)
    return '/'.join(forms)


def western_spelling(row):
    # Same spelling corrections as osfans/MCPDict tools/tables/西儒耳目資.py.
    initial = row[1].replace('c̹', 'ç').replace('Ø', '')
    if '\u0351' in initial:
        initial = 'ʻ' + initial.replace('\u0351', '')
    final = row[2].replace('ụ', 'ụ').replace('ė', 'ė').replace('ȯ', 'ȯ')
    if row[4] in ('禅', '顏'):
        final = final.replace('é', 'ê')
    if row[6] == '算篹撰':
        initial = 's'
    return initial + final


def menggu_readings(headings, rows):
    readings = defaultdict(set)
    for char, ipa, note in rows:
        if note:
            readings[char, note.split()[0], ipa[-1]].add(ipa)
    for _, sections in headings:
        for tone, groups in sections:
            number = str('平上去入'.index(tone) + 1)
            for group in groups:
                group.append(['', '', '', tone])
                spelling = group[1].replace('₂', '2')
                candidates = set()
                for char in group[2]:
                    candidates.update(readings.get((char, spelling, number), ()))
                if len(candidates) == 1:
                    group.append(list(candidates))
