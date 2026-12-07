# Pitwall Sans 만들기: Pretendard 1.3.9 Regular·Medium·SemiBold(OTF)를 줄여 app/assets/fonts/PitwallSans-*.otf를 만든다.
#
# 남기는 글자:
#   1. KS X 1001 한글 2350자 (EUC-KR 0xB0A1~0xC8FE를 풀어 얻는다)
#   2. 아래 RANGES의 라틴·문장부호·기호 블록
#   3. app/lib/**/*.dart, app/assets/release_notes.json에 쓰인 모든 글자 (주석 포함)
# 원본 Pretendard에도 없는 글자(이모지 등)는 tool/subset_font_missing.txt에 적는다. 그 글자는 대체 글꼴이 그린다.
# test/theme/font_coverage_test.dart가 앱 문구의 모든 글자가 글꼴에 있거나 이 목록에 있는지 본다.
#
# OFL 예약 이름(Pretendard) 때문에 글꼴 안 이름은 Pitwall Sans로 바꾼다. 라이선스 파일은 그대로 둔다.
#
# 쓰는 법 (fonttools 4.x, 저장소에 넣지 않는 venv에서):
#   python -m venv %TEMP%\ft && %TEMP%\ft\Scripts\pip install fonttools
#   %TEMP%\ft\Scripts\python -I app/tool/subset_font.py <Pretendard OTF 폴더>
# 원본 OTF는 https://github.com/orioncactus/pretendard/releases/tag/v1.3.9 의 Pretendard-1.3.9.zip
# public/static/Pretendard-{Regular,Medium,SemiBold}.otf (또는 이 저장소 기록의 app/assets/fonts/Pretendard-*.otf).
#
# 숲 테마 화면 글꼴(고운돋움)도 같은 글자 기준으로 줄인다(예약 이름 없음, 이름 그대로):
#   %TEMP%\ft\Scripts\python -I app/tool/subset_font.py --gowun <GowunDodum-Regular.ttf>
# 원본은 https://github.com/google/fonts/tree/main/ofl/gowundodum (OFL.txt는 assets/fonts/GowunDodum-OFL.txt).
# 원본에 힌팅이 없다(--no-hinting은 그대로 둔다). 원본에 없는 글자는 본문 글꼴이 그린다(목록에 적지 않는다).
#
# 줄이는 명령 (굵기마다 같다):
#   pyftsubset <src>/Pretendard-<W>.otf --unicodes-file=<글자 목록> --layout-features='*' --name-IDs='*'
#     --name-languages='*' --notdef-outline --output-file=<임시>.otf

import pathlib
import subprocess
import sys
import tempfile

from fontTools.ttLib import TTFont

WEIGHTS = ['Regular', 'Medium', 'SemiBold']
RANGES = [(0x20, 0x7E), (0xA0, 0x24F), (0x2000, 0x206F), (0x20A0, 0x20CF), (0x2100, 0x214F), (0x2150, 0x218F),
          (0x2190, 0x21FF), (0x2200, 0x22FF), (0x2300, 0x23FF), (0x2460, 0x24FF), (0x2500, 0x257F), (0x2580, 0x259F),
          (0x25A0, 0x25FF), (0x2600, 0x26FF), (0x2700, 0x27BF), (0x3000, 0x303F), (0x3131, 0x318E), (0x3200, 0x32FF),
          (0xFF01, 0xFF5E), (0xFFE0, 0xFFEE)]

APP = pathlib.Path(__file__).resolve().parent.parent


def ksx1001_hangul():
    out = set()
    for hi in range(0xB0, 0xC9):
        for lo in range(0xA1, 0xFF):
            try:
                c = bytes([hi, lo]).decode('euc-kr')
            except UnicodeDecodeError:
                continue
            if 0xAC00 <= ord(c) <= 0xD7A3:
                out.add(ord(c))
    assert len(out) == 2350, len(out)
    return out


def app_chars():
    files = list((APP / 'lib').rglob('*.dart')) + [APP / 'assets' / 'release_notes.json']
    return {ord(c) for f in files for c in f.read_text(encoding='utf-8') if ord(c) >= 0x20}


def rename(font, style):
    fam, ps = 'Pitwall Sans', 'PitwallSans-' + style
    full = fam if style == 'Regular' else fam + ' ' + style
    ver = next(n.toUnicode() for n in font['name'].names if n.nameID == 5)
    values = {1: full, 2: 'Regular', 3: ps + ';' + ver, 4: full, 6: ps, 16: fam, 17: style}
    for n in font['name'].names:
        if n.nameID in values:
            n.string = values[n.nameID]
    cff = font['CFF '].cff
    cff.fontNames = [ps]
    top = cff.topDictIndex[0]
    top.FullName = full
    top.FamilyName = fam


def main(src):
    src = pathlib.Path(src)
    used = app_chars()
    wanted = ksx1001_hangul() | used
    for a, b in RANGES:
        wanted.update(range(a, b + 1))
    original = TTFont(src / 'Pretendard-Regular.otf').getBestCmap()
    missing = sorted(c for c in used if c not in original)
    (APP / 'tool' / 'subset_font_missing.txt').write_text(
        ''.join(f'U+{c:04X}\n' for c in missing), encoding='ascii', newline='\n')
    with tempfile.TemporaryDirectory() as tmp:
        unicodes = pathlib.Path(tmp) / 'unicodes.txt'
        unicodes.write_text(','.join(f'U+{c:04X}' for c in sorted(wanted)), encoding='ascii')
        for w in WEIGHTS:
            out = pathlib.Path(tmp) / f'{w}.otf'
            subprocess.run([sys.executable, '-m', 'fontTools.subset', str(src / f'Pretendard-{w}.otf'),
                            f'--unicodes-file={unicodes}', '--layout-features=*', '--name-IDs=*',
                            '--name-languages=*', '--notdef-outline', f'--output-file={out}'], check=True)
            font = TTFont(out)
            rename(font, w)
            dest = APP / 'assets' / 'fonts' / f'PitwallSans-{w}.otf'
            font.save(dest)
            print(dest.name, dest.stat().st_size)
    print('missing in Pretendard:', len(missing))


def gowun(src):
    wanted = ksx1001_hangul() | app_chars()
    for a, b in RANGES:
        wanted.update(range(a, b + 1))
    wanted &= set(TTFont(src).getBestCmap())
    dest = APP / 'assets' / 'fonts' / 'GowunDodum-Regular.ttf'
    with tempfile.TemporaryDirectory() as tmp:
        unicodes = pathlib.Path(tmp) / 'unicodes.txt'
        unicodes.write_text(','.join(f'U+{c:04X}' for c in sorted(wanted)), encoding='ascii')
        subprocess.run([sys.executable, '-m', 'fontTools.subset', str(src), f'--unicodes-file={unicodes}',
                        '--layout-features=*', '--name-IDs=*', '--name-languages=*', '--notdef-outline',
                        '--no-hinting', '--desubroutinize', f'--output-file={dest}'], check=True)
    print(dest.name, dest.stat().st_size)


if __name__ == '__main__':
    if sys.argv[1] == '--gowun':
        gowun(sys.argv[2])
    else:
        main(sys.argv[1])
