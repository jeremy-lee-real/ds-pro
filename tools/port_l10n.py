"""把上游 l10n parts 里我们还没有的键并入我们的 parts。

用法（在 dsh-Go-main 里）：
    python tools/port_l10n.py <上游 app/lib/l10n/parts 路径>

规则：
- 上游有、我们没有的 part 文件：整份复制（品牌名替换后）。
- 两边都有的 part：只补「我们没有的键」，连同它的 @key 元数据一起。
- 值里的 DSH Go 一律换成 DS Pro（我们是 fork）。
- 已有的键一个都不动，保持我们自己的措辞。
"""

import json
import pathlib
import sys

OUR = pathlib.Path('app/lib/l10n/parts')
BRAND = [('DSH Go', 'DS Pro'), ('dsh go', 'ds pro')]


def rebrand(text):
    for a, b in BRAND:
        text = text.replace(a, b)
    return text


def rebrand_value(value):
    return value


def main():
    upstream = pathlib.Path(sys.argv[1])
    added_parts = []
    added_keys = 0

    for up_file in sorted(upstream.glob('*.arb')):
        name = up_file.name
        ours = OUR / name
        up = json.loads(up_file.read_text(encoding='utf-8'))
        if not ours.exists():
            # 整份新文件：值里的品牌名换掉
            new = {}
            for key, value in up.items():
                if isinstance(value, str) and not key.startswith('@'):
                    new[key] = rebrand(value)
                else:
                    new[key] = rebrand(value) if isinstance(value, str) else value
            ours.parent.mkdir(parents=True, exist_ok=True)
            ours.write_text(json.dumps(new, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
            added_parts.append(name)
            continue

        cur = json.loads(ours.read_text(encoding='utf-8'))
        missing = [k for k in up if k not in cur]
        if not missing:
            continue
        for key in missing:
            value = up[key]
            if isinstance(value, str):
                cur[key] = rebrand(value)
            else:
                cur[key] = value
            added_keys += 1
        ours.write_text(json.dumps(cur, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

    print(f'new part files: {len(added_parts)} -> {added_parts}')
    print(f'keys added: {added_keys}')


if __name__ == '__main__':
    main()