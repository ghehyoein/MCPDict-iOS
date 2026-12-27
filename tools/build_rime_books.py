"""Index attested headings only. Never infer a category from a reconstruction."""
import csv
import hashlib
import io
import json
from pathlib import Path
import re
from urllib.parse import quote
from urllib.request import urlopen

from rime_families import group_families
from rime_readings import guangyun, zhongyuan, western_spelling, menggu_readings

BASE = Path(__file__).parent
EXTERNAL = BASE / 'rime_sources.json'


class Book:
    def __init__(self):
        self.headings = {}

    def add(self, name, characters, section="", *, initial="", caption="", head="", note="", source=None, features=(), reading=""):
        # The source key distinguishes identically labelled groups. Preserve
        # independent readings and keep each gloss next to its own headword.
        if not name:
            return
        key = (initial or "", caption or "", head, source, features)
        for char in characters:
            if char and char != "□":
                groups = self.headings.setdefault(name, {}).setdefault(section, {})
                notes, raw = groups.setdefault(key, {}).setdefault(char, ([], reading))
                if reading and not raw:
                    groups[key][char] = (notes, reading)
                elif reading and raw != reading:
                    raise ValueError(f"Conflicting readings for {name} {section} {char}")
                if note and note not in notes:
                    notes.append(note)

    @staticmethod
    def entries(groups):
        for (initial, caption, head, _, features), chars in groups.items():
            notes, readings = zip(*chars.values())
            glosses = ["\n".join(values) for values in notes] if any(notes) else []
            entry = [initial, caption, list(chars), glosses, head]
            if features or any(readings):
                entry.append(features or ("", "", "", ""))
            if any(readings):
                # Some groups contain distinct spellings. Keep those readings
                # aligned by character without splitting the original group.
                entry.append([readings[0]] if len(set(readings)) == 1 else readings)
            yield entry

    def data(self):
        return [[name, [[section, list(self.entries(groups))] for section, groups in sections.items()]]
                for name, sections in self.headings.items()]


def fetch(url, digest):
    data = urlopen(url, timeout=60).read()
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError(url)
    return io.BytesIO(data)


def refresh_external():
    """Run manually with openpyxl. The app builds use only the checked-in projection."""
    import openpyxl
    sources = {}
    root = 'https://raw.githubusercontent.com/direct-phonology/rephon/18f065d64892d81566fb4133a3a66dbfe25c81f3/data/raw/'
    for name, file, digest in [
        ('王力', '002_先秦_王力系統.xlsx', '8f514647dbbbee835f32853398a940769bf3786d692ba8cdffae5e7cb69f27c0'),
        ('李方桂', '005_先秦_李方桂系統.xlsx', 'd09ea2240141008d4f7ba67b64d4e4ce5734488ad9348d5f78db2751f66da19e'),
    ]:
        sheet = openpyxl.load_workbook(fetch(root + quote(file), digest), read_only=True).active
        rows = iter(sheet.values)
        assert next(rows)[1:6] == ('字', '韻部', '聲母', '韻母', '備註')
        book = Book()
        for _, char, heading, initial, final, note in rows:
            book.add(heading, [char], initial=initial, caption=final, note=note)
        sources[name] = book.data()

    url = 'https://raw.githubusercontent.com/nk2028/menggu-ziyun-data/9e4bc2d2f80e919929238a70c07f4dd730d86a6f/data.tsv'
    table = fetch(url, 'ecd0e014d597b67212186c3e84ec6732ece52c035be80f3c47b314fe3415aa65')
    book = Book()
    for row in csv.DictReader(io.TextIOWrapper(table, encoding='utf8'), delimiter='\t'):
        book.add(row['韻部'], [row['字頭']], row['聲調'], source=row['小韻號'],
                 caption=row['八思巴字'], note='\n'.join(filter(None, [row['釋義'], row['注釋']])))
    sources['蒙古字韻'] = book.data()
    EXTERNAL.write_text(json.dumps(sources, ensure_ascii=False, separators=(',', ':')), encoding='utf8')


# In the two source tables with unencoded headwords, each IDS is one
# binary operator and two components. It has one reading and one gloss.
HEADWORD = r'(?:[⿰⿱⿺]..|[㐀-䶿一-鿿豈-﫿𠀀-\U0003347F])'


def han(text):
    return re.findall(HEADWORD, re.sub(r'\([^()]*\)', '', text))


def glossed_headwords(text):
    for item in re.finditer(rf'({HEADWORD})((?:\([^()]*\))*)', text):
        yield item.groups()


def build_rime_books(checkout, output):
    data = checkout / 'tools/tables/data'
    def rows(name, skip=True):
        with (data / name).open(encoding='utf-8-sig', newline='') as file:
            reader = csv.reader(file, delimiter='\t', quoting=csv.QUOTE_NONE)
            if skip:
                next(reader)
            yield from reader

    books = {}
    def book(title):
        return books.setdefault(title, Book())

    for row in rows('廣韻.tsv'):
        openness, division, subclass = re.fullmatch(
            r".([開合]?)([一二三四])([ABC]?).[平上去入]", row[2]).groups()
        # The 平水韻 heading determines the tone, even for editorial exceptions
        # where the reconstructed 切韻 position carries a different tone.
        tone = '平' if row[6][1] == '平' else row[6][0]
        book('平水韻').add(row[6], han(row[1]), row[5], initial=row[2][0], source=row[0],
                       caption=row[7], note=row[-1], reading=guangyun(row), features=(openness, division, subclass, tone))
    title = None
    for n, line in enumerate((data / '集韻.md').read_text(encoding='utf8').splitlines()):
        if line.startswith('# '):
            tone = line.split()[2][0]
            title = None
        elif line.startswith('## '):
            group, caption = n, ''
            title = None if line.startswith('## 韻例') else tone + '聲' + line[3:].split('`')[0]
        elif title and line.startswith('### '):
            group, caption = n, line[4:].split()[0]
        elif title and not line.startswith('#') and line.endswith('`'):
            words, _, note = line[:-1].partition('`')
            book('集韻').add(title, han(words), caption=caption, note=note, source=group,
                             features=("", "", "", tone))
    for row in rows('中原音韻.tsv'):
        book('中原音韻').add(row[3][:2], han(row[1]), row[3][2:] + ' · ' + row[4],
                         initial=row[2], head=row[0], reading=zhongyuan(row), features=(row[3][2:3], "", "", row[4]),
                         note='\n'.join(filter(None, row[10:12])))
    fy_tones = {'53': '1', '21': '2', '35': '3', '23': '4', '33': '5',
                '22': '6', '5': '7a', '3': '7b', '2': '8'}
    for row in rows('《分韻撮要》擬音及粵拼(壁魚本)-KC-2026.7.4.tsv'):
        book('分韻撮要').add(row[2], han(row[0]), row[4], initial=row[1], head=row[3], note=row[5],
                                reading=row[6] + row[7] + fy_tones[row[8]] + '\t' + ''.join(row[9:12]),
                                features=("", "", "", row[4]))
    western = {note.split()[0]: ipa.strip('`') for _, ipa, note in rows('../output/西儒耳目資.tsv')}
    for n, row in enumerate(rows('西儒耳目資·列音韻譜.tsv')):
        if len(row) >= 7 and row[0].isdigit():
            fanqie = ''.join(row[3:5])
            caption = ' · '.join(filter(None, (row[2], fanqie + '切' if fanqie else '')))
            for field in (5, 6):
                book('西儒耳目資').add('攝 ' + row[0], han(row[field]), initial=row[1], caption=caption,
                                   note='半圈字' if field == 6 else '', source=n, reading=western.get(western_spelling(row), ''))
    jing = book('荆音韻彙')
    for row in rows('../output/1792宜興.tsv'):
        for match in re.finditer('〚(.)(.)(.*?)〛', row[1]):
            ipa = row[1].split('〚')[0]
            jing.add(match[2], [row[0]], match[3], initial=match[1], note=row[2], source=ipa, reading=ipa,
                     features=(match[3][:1], '', '', match[3][1:]))
    jing.headings = {k: jing.headings[k] for k in '音隨泉更何法畫一翻查諸聲要宜諧俗從吾方言求而各得'}
    ipa_symbols = str.maketrans({'ʥ': 'dʑ', 'ʦ': 'ts', 'ʧ': 'tʃ', 'ʨ': 'tɕ'})
    for n, row in enumerate(rows('苏州评弹音韵.tsv')):
        if len(row) >= 4:
            # Parentheses qualify the immediately preceding character.
            for word, note in glossed_headwords(row[3]):
                book('蘇州評彈音韻').add(row[1], [word], caption=row[2],
                                     reading=row[0].translate(ipa_symbols),
                                     note=note, source=n,
                                     features=('', '', '', row[0][-1:] if row[0][-1:].isdigit() else ''))
    for line in (data / 'DrienghTriang.txt').read_text().splitlines()[1:]:
        row = line.split(' ')  # Empty columns must survive.
        book('鄭張尚芳').add(row[10], [row[0]], row[11], caption=row[12], note=row[16], reading=row[13])
    for row in rows('古音匯纂.tsv', skip=False):
        # Variant spellings can precede the numbered readings. Keep each
        # explicit heading in the header, never extract from later citations.
        for field in row[2:]:
            if field.startswith(('▲', '　', '△')):
                break
            for heading in re.findall(r'([東冬蒸侵支歌微脂之幽魚侯文真元談耕錫宵陽屋緝月葉質職藥覺鐸物漁鱼候])部', field):
                book('古音匯纂').add(heading, [row[0]], source=row[0], note=field)
    result = {title: b.data() for title, b in books.items()}
    for name in ('集韻', '平水韻'):
        result[name] = group_families(name, result[name])
    result.update(json.loads(EXTERNAL.read_text(encoding='utf8')))
    menggu_readings(result['蒙古字韻'], rows('../output/蒙古字韻.tsv'))
    for title, groups in result.items():
        print(title, len(groups), sum(len(item[2]) for _, sections in groups for section in sections for item in section[1]))
        (output / ('rimes-' + title + '.json')).write_text(
            json.dumps(groups, ensure_ascii=False, separators=(',', ':')), encoding='utf8')


if __name__ == '__main__':
    refresh_external()
