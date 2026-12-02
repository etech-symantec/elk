#!/usr/bin/env python3
"""Keep the checked-in OneClick release metadata and Wizard bundles in sync.

Run: python3 tools/sync_version.py
Check: python3 tools/sync_version.py --check
Change ONLY _internal/docs/VERSION when preparing the next release.
"""
import argparse
import base64
import gzip
import io
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
VERSION = ROOT / '_internal/docs/VERSION'
BUILD = 'version-auto-sync'  # Report fallback only; Wizard stamp owns version.json build


def changed_text(path, transform, check):
    if not path.exists():
        return []
    before = path.read_text(encoding='utf-8')
    after = transform(before)
    if before == after:
        return []
    if not check:
        path.write_text(after, encoding='utf-8')
    return [path.relative_to(ROOT).as_posix()]


def replace_one(text, regex, repl, label):
    result, count = re.subn(regex, repl, text, count=1, flags=re.M)
    if count != 1:
        raise ValueError(f'Expected one {label}, found {count}')
    return result


def repair_report_db_mode(s):
    """Recover the duplicated suffix from the initial DB-mode report edit."""
    if '# ---------------------------------------------------------------- DB storage mode (read-only)' not in s:
        return s
    start = s.index('report_db_modes() {')
    a = s.index('    summary=""', start)
    tail = r"\t' read -r mode count; do"
    b = s.index(tail, a)
    marker = '# ---------------------------------------------------------------- es\nif want es; then'
    # The damaged copy expands a shell dollar-quote into the entire report
    # suffix. Remove that duplicate only, retaining the original report body.
    expected = "    summary=\"\"\n    while IFS=$'" + tail
    if not s.startswith(expected, a):
        if s.count(marker) != 1 or 'HTML_TAIL' not in s[a:b] or 'exit 0' not in s[a:b]:
            raise ValueError('Unexpected report DB-mode corruption; refuse to guess')
        s = s[:a] + expected + s[b+len(tail):]
    old = '  section "Elasticsearch 상태"\n  if (( HAVE_JQ )) && es_up; then'
    new = '  section "Elasticsearch 상태"\n  report_db_modes\n  if (( HAVE_JQ )) && es_up; then'
    if old in s:
        s = s.replace(old, new, 1)
    meaning = "  [/클러스터 상태/,'Elasticsearch 클러스터가 정상적으로 샤드를 운영 중인지 확인합니다. green이 정상입니다.'],"
    extra = (
        r"  [/DB 종류 \(설치 설정\)/,'설치 환경 파일의 ES_INDEX_MODE 값입니다. 실제 인덱스 저장 방식과 다를 수 있습니다.']," + '\n'
        + r"  [/DB 종류 \(인덱스 템플릿\)/,'인덱스 템플릿에 직접 지정된 신규 인덱스 저장 방식입니다. 기존 인덱스는 자동 변환되지 않습니다.']," + '\n'
        + r"  [/DB 종류 \(/,'실제 로그 인덱스의 index.mode를 유형별로 집계합니다. 기존 및 신규 저장 방식이 혼재할 수 있습니다.']," + '\n'
    )
    if extra not in s:
        s = s.replace(meaning, extra + meaning, 1)
    if s.count(marker) != 1 or s.count('  report_db_modes\n') != 1:
        raise ValueError('Report DB-mode integration must occur exactly once')
    return s


def sync_version(check=False):
    ver = VERSION.read_text(encoding='utf-8').strip()
    if not re.fullmatch(r'\d+\.\d+\.\d+', ver):
        raise ValueError('VERSION must be MAJOR.MINOR.PATCH, e.g. 2.9.46')
    dirty = []

    for name in ['install-elk.sh', 'elk-patch.sh', 'elk-report.sh']:
        path = ROOT / '_internal/core' / name
        def update(s):
            if name == 'install-elk.sh':
                s = replace_one(s, r'^# ELK Auto Installer v[0-9.]+$', f'# ELK Auto Installer v{ver}', 'installer comment')
            s = replace_one(s, r'^ELK_AUTO_VERSION="[^"]*"$', f'ELK_AUTO_VERSION="{ver}"', name+' version')
            if name == 'elk-report.sh':
                s = repair_report_db_mode(s)
                s = replace_one(s, r'^ELK_AUTO_BUILD="\$\{ELK_AUTO_BUILD:-[^}]*\}"$', f'ELK_AUTO_BUILD="${{ELK_AUTO_BUILD:-{BUILD}}}"', 'report build')
            return s
        dirty += changed_text(path,update,check)

    # Canonical release label is metadata; avoid replacing historical changelog entries.
    for name,pat,repl in [
        ('_internal/docs/README.md', r'^# ELK OneClick v[0-9.]+$', f'# ELK OneClick v{ver}'),
        ('_internal/docs/CHANGELOG.md',r'^# v[0-9.]+$',f'# v{ver}')
    ]:
        dirty += changed_text(ROOT/name, lambda s,pat=pat,repl=repl:replace_one(s,pat,repl,name),check)

    # The top-level README is release-facing documentation. Normalize every
    # versioned install artifact reference, including older examples, while
    # leaving unrelated historical change descriptions intact.
    def update_root_readme(s):
        s = re.sub(r'(elk-(?:oneclick-install|auto-install|auto-installer)-v)\d+\.\d+\.\d+(\.(?:sh|cmd|zip))',
                   lambda m: m.group(1)+ver+m.group(2), s)
        # Version in the report section heading / illustrative build caption.
        s = re.sub(r'^## v\d+\.\d+\.\d+ · HTML 점검 리포트',
                   f'## HTML 점검 리포트 (현재 v{ver})',s,flags=re.M)
        s = re.sub(r'`v\d+\.\d+\.\d+ · 빌드 [a-z]+(?:-[a-z]+){3}`',
                   f'`v{ver} · 빌드 (Wizard 하단 자동 생성값)`',s)
        return s
    dirty += changed_text(ROOT/'README.md',update_root_readme,check)

    # The PowerShell runner never hardcodes a release. It always reads the generated SH marker.
    ps = ROOT / '_internal/tools/run-remote-deploy.ps1'
    if ps.exists():
        pscontent = ps.read_text(encoding='utf-8')
        if not ('Get-ShellMeta $Script' in pscontent and "'ONECLICK_PAYLOAD_VERSION'" in pscontent):
            raise ValueError('PowerShell runner must detect version from SH metadata')

    # version.json uses the SAME stamp as the Wizard. Never use a fixed build label.
    # Run sync_wizard.py after this tool, then run this tool a second time: the
    # first wizard synchronization may change the content-derived stamp.
    wizard_source = ROOT/'assets/wizard-engine.js' if (ROOT/'assets/wizard-engine.js').exists() else ROOT/'config-wizard.html'
    wizard_text = wizard_source.read_text(encoding='utf-8')
    m_build = re.search(r"const WIZARD_BUILD='([a-z]+(?:-[a-z]+){3}|[0-9a-f]{8})'", wizard_text)
    wizard_build = m_build.group(1) if m_build else 'BUILDSTAMP'
    dirty += changed_text(ROOT/'version.json',lambda _:json.dumps({'version':ver,'build':wizard_build},ensure_ascii=False,indent=2)+'\n',check)

    wizard = wizard_source
    def sync_wizard(s):
        s = replace_one(s, r"^const PKG_VER='[^']*';", f"const PKG_VER='{ver}';", 'wizard version')
        # sync_wizard.py owns the content-based build stamp. Keep a valid stamp
        # unchanged; only normalize a legacy arbitrary build name once.
        s = re.sub(r"(const WIZARD_BUILD=')[^']*(';)", lambda m: m.group(0) if re.fullmatch(r'[0-9a-f]{8}|[a-z]+(?:-[a-z]+){3}|BUILDSTAMP', m.group(0).split("'")[1]) else m.group(1)+'BUILDSTAMP'+m.group(2), s, count=1)
        s = replace_one(s,r'(?<=L\.push\(")ONECLICK_PAYLOAD_VERSION=\x27[0-9.]+\x27(?="\);)', f"ONECLICK_PAYLOAD_VERSION='{ver}'",'payload marker')
        # Release-facing Wizard labels and generated command examples. Only touch
        # readable markup/JS, not the large base64-encoded bundled files.
        if wizard == ROOT / 'config-wizard.html':
            s = replace_one(s, r'<title>ELK Oneclick Installer v[0-9.]+</title>',
                            f'<title>ELK Oneclick Installer v{ver}</title>', 'wizard title')
            s = replace_one(s, r'<div class="brand">ELK Oneclick Installer <small>v[0-9.]+</small></div>',
                            f'<div class="brand">ELK Oneclick Installer <small>v{ver}</small></div>', 'wizard header')
        s = re.sub(r'elk-oneclick-install-v[0-9]+\.[0-9]+\.[0-9]+\.sh',
                   f'elk-oneclick-install-v{ver}.sh', s)
        s = re.sub(r'ELK One-Click Installer v[0-9]+\.[0-9]+\.[0-9]+',
                   f'ELK One-Click Installer v{ver}', s)

        # Bundles are exclusively generated by tools/sync_wizard.py.
        return s
    dirty += changed_text(wizard,sync_wizard,check)
    if wizard == ROOT / 'assets/wizard-engine.js':
        for page in ('config-wizard.html', 'patch.html', 'inspect.html'):
            def sync_page(t):
                t = re.sub(r'(<div class="brand">ELK Oneclick Installer <small>v)[0-9.]+(</small></div>)',
                           lambda m: m.group(1)+ver+m.group(2), t)
                # The browser must load the matching release script, not a cached older engine.
                return re.sub(r'(src="assets/(?:wizard-engine|db-mode-review)\.js)(?:\?[^"]*)?"',
                              lambda m: m.group(1)+'?v='+ver+'"', t)
            dirty += changed_text(ROOT/page, sync_page, check)
    print(f'OneClick canonical VERSION: {ver}; Wizard build: {wizard_build}')
    if dirty:
        print(('OUT OF SYNC:' if check else 'SYNCED:')+' '+', '.join(dirty))
    else:
        print('All versions already synchronized')
    return bool(dirty)

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--check',action='store_true',help='Exit 1 when generated metadata needs refresh')
    args=parser.parse_args()
    try:
        dirty=sync_version(check=args.check)
    except (ValueError,OSError,KeyError) as exc:
        print('ERROR:',exc,file=sys.stderr)
        raise SystemExit(2)
    raise SystemExit(1 if args.check and dirty else 0)
