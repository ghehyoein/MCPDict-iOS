"""Four-tone correspondences for the headings in 集韻.md and 廣韻.tsv.

Columns are 平上去入. A dash marks an absent heading. Keep the original
graphs from each book, including supplementary-plane characters.
"""

import re

TONES = '平上去入'

JIYUN = """
東董送屋 冬-宋𣵽 鍾腫用燭 江講絳覺 支紙寘- 脂旨至- 之止志- 微尾未-
魚語御- 虞噳遇- 模姥莫- 齊薺霽- --祭- --夳- 佳蟹卦- 皆駭怪- --夬-
灰賄隊- 咍海代- --廢- 眞軫震質 諄準稕術 臻--櫛 文吻問勿 欣隱焮迄
元阮願月 魂混慁没 痕很恨- 寒旱翰曷 桓緩換末 𠜂潸諫舝 山産襉黠
先銑霰㞕 㒨𤣗綫𧀼 蕭篠嘯- 宵小笑- 爻巧效- 𩫞晧号- 歌哿箇- 戈果過-
麻馬禡- 陽養漾藥 唐蕩宕鐸 庚梗映陌 耕耿諍麥 清靜勁㫺 青迥徑錫
蒸抍證職 登等隥德 尤有宥- 侯𠪀𠊱- 幽黝幼- 侵𡪢沁緝 覃感勘合 談𠭖闞盇
鹽琰豔葉 沾忝栝帖 嚴儼驗業 咸豏陷洽 銜檻㽉狎 凡范梵乏
"""

PINGSHUI = """
東董送屋 冬腫宋沃 江講絳覺 支紙寘- 微尾未- 魚語御- 虞麌遇- 齊薺霽- --泰-
佳蟹卦- 灰賄隊- 真軫震質 文吻問物 元阮願月 寒旱翰曷 刪潸諫黠 先銑霰屑
蕭篠嘯- 肴巧效- 豪皓號- 歌哿箇- 麻馬禡- 陽養漾藥 庚梗敬陌 青迥徑錫
蒸--職 尤有宥- 侵寢沁緝 覃感勘合 鹽琰豔葉 咸豏陷洽
"""

# 平水韻 shares 迥 and 徑 across two families. Distinguish their subdivisions
# by the attested 廣韻 heading, without copying the same entry to both.
ZHENG_SECTIONS = {'上聲42拯', '上聲43等', '去聲47證', '去聲48嶝'}


def group_families(book, headings):
    jiyun = book == '集韻'
    mapping = {}
    grouped = {}
    for row in (JIYUN if jiyun else PINGSHUI).split():
        family = row.lstrip('-')[0]
        grouped[family] = []
        for tone, graph in zip(TONES, row, strict=True):
            if graph != '-':
                key = (tone, graph)
                if key in mapping:
                    raise ValueError((book, 'duplicate heading', key))
                mapping[key] = family

    for title, sections in headings:
        if jiyun:
            tone, graph = re.fullmatch(r'(.)聲(.)第.+', title).groups()
        else:
            register, graph = re.fullmatch(r'(上平|下平|[上去入]声)\d+(.)', title).groups()
            tone = '平' if register.endswith('平') else register[0]
        family = mapping.pop((tone, graph))
        for source, entries in sections:
            target = '蒸' if not jiyun and source in ZHENG_SECTIONS else family
            label = title if jiyun else f'{title} · {source}'
            grouped[target].append([label, entries, tone + graph])
    if mapping or any(not sections for sections in grouped.values()):
        raise ValueError((book, 'unmatched headings', mapping))
    return [[family, sections] for family, sections in grouped.items()]
