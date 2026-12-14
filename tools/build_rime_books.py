"""Index attested headings only. Never infer a category from a reconstruction."""
import csv
import hashlib
import io
import json
from pathlib import Path
import re
from urllib.parse import quote
from urllib.request import urlopen

BASE = Path(__file__).parent
EXTERNAL = BASE / 'rime_sources.json'


class Book:
    def __init__(self):
        self.headings = {}

    def add(self, name, characters, section=""):
        if not name:
            return
        for char in characters:
            if char and char != "□":
                self.headings.setdefault(name, {}).setdefault(section, {})[char] = None

    def data(self):
        return [[name, [[section, list(chars)] for section, chars in sections.items()]]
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
        assert next(rows)[1:3] == ('字', '韻部')
        book = Book()
        for _, char, heading, *_ in rows:
            book.add(heading, [char])
        sources[name] = book.data()

    url = 'https://raw.githubusercontent.com/nk2028/menggu-ziyun-data/9e4bc2d2f80e919929238a70c07f4dd730d86a6f/data.tsv'
    table = fetch(url, 'ecd0e014d597b67212186c3e84ec6732ece52c035be80f3c47b314fe3415aa65')
    book = Book()
    for row in csv.DictReader(io.TextIOWrapper(table, encoding='utf8'), delimiter='\t'):
        book.add(row['韻部'], [row['字頭']], row['聲調'])
    sources['蒙古字韻'] = book.data()
    EXTERNAL.write_text(json.dumps(sources, ensure_ascii=False, separators=(',', ':')), encoding='utf8')


def han(text):
    # Exclude parenthesized IDS and notes, not the components of a missing glyph.
    return re.findall(r'[㐀-䶿一-鿿豈-﫿𠀀-\U0003347F]', re.sub(r'\([^()]*\)', '', text))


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
        book('平水韻').add(row[6], han(row[1]), row[5])
    for row in rows('切韻正心5.27.tsv'):
        if len(row) >= 10:
            book('切韻正心').add(row[5], han(row[9]), row[1])
    title = None
    for line in (data / '集韻.md').read_text().splitlines():
        if line.startswith('# '):
            tone = line.split()[2][0]
            title = None
        elif line.startswith('## '):
            title = None if line.startswith('## 韻例') else tone + '聲' + line[3:].split('`')[0]
        elif title and not line.startswith('#') and line.endswith('`'):
            book('集韻').add(title, han(line.split('`')[0]))
    for row in rows('中原音韻.tsv'):
        book('中原音韻').add(row[3][:2], han(row[1]), row[3][2:] + ' · ' + row[4])
    for row in rows('《分韻撮要》擬音及粵拼(壁魚本)-KC-2026.7.4.tsv'):
        book('分韻撮要').add(row[2], han(row[0]), row[4])
    for row in rows('西儒耳目資·列音韻譜.tsv'):
        if len(row) >= 7 and row[0].isdigit():
            book('西儒耳目資').add('攝 ' + row[0], han(row[5] + row[6]))
    jing = book('荆音韻彙')
    for row in rows('../output/1792宜興.tsv'):
        for match in re.finditer('〚.(.)(.*?)〛', row[1]):
            jing.add(match[1], [row[0]], match[2])
    jing.headings = {k: jing.headings[k] for k in '音隨泉更何法畫一翻查諸聲要宜諧俗從吾方言求而各得'}
    for row in rows('苏州评弹音韵.tsv'):
        if len(row) >= 4:
            book('蘇州評彈音韻').add(row[1], han(row[3]))
    for line in (data / 'DrienghTriang.txt').read_text().splitlines()[1:]:
        row = line.split(' ')  # Empty columns must survive.
        book('鄭張尚芳').add(row[10], [row[0]], row[11])
    for row in rows('古音匯纂.tsv', skip=False):
        # Variant spellings can precede the numbered readings. Keep each
        # explicit heading in the header, never extract from later citations.
        for field in row[2:]:
            if field.startswith(('▲', '　', '△')):
                break
            for heading in re.findall(r'([東冬蒸侵支歌微脂之幽魚侯文真元談耕錫宵陽屋緝月葉質職藥覺鐸物漁鱼候])部', field):
                book('古音匯纂').add(heading, [row[0]])
    result = {title: b.data() for title, b in books.items()}
    result.update(json.loads(EXTERNAL.read_text(encoding='utf8')))
    for title, groups in result.items():
        print(title, len(groups), sum(len(chars) for _, sections in groups for _, chars in sections))
        (output / ('rimes-' + title + '.json')).write_text(
            json.dumps(groups, ensure_ascii=False, separators=(',', ':')), encoding='utf8')


if __name__ == '__main__':
    refresh_external()
