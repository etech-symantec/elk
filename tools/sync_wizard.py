#!/usr/bin/env python3
"""config-wizard.html 안에 들어 있는 파일 사본을 저장소의 실제 파일로 다시 채웁니다.

Wizard는 (1) 생성하는 단일 설치 파일(.sh)과 (2) 다운로드하는 ZIP 안에 아래 파일들을 넣기 위해
사본을 내장하고 있습니다. 저장소의 파일을 고친 뒤에는 반드시 이 스크립트를 실행하세요.

  python3 tools/sync_wizard.py            # 내장 사본 + SHA256SUMS.txt 갱신
  python3 tools/sync_wizard.py --check    # 갱신이 필요하면 종료코드 1 (CI에서 사용)
  python3 tools/sync_wizard.py --extract-js out.js   # Wizard의 <script>를 파일로 추출(문법 검사용)
"""
import argparse, base64, gzip, hashlib, json, re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WIZ = ROOT / 'assets/wizard-engine.js' if (ROOT / 'assets/wizard-engine.js').exists() else ROOT / 'config-wizard.html'

# 생성되는 단일 설치 파일(.sh)에 들어가는 파일: Wizard 내부 이름 -> (저장소 경로, ZIP 내 경로와 동일)
EMBEDDED = {
    'install-elk.sh':             '_internal/core/install-elk.sh',
    'check-elk.sh':               '_internal/core/check-elk.sh',
    'proxysg-log-process.sh':       '_internal/core/proxysg-log-process.sh',
    'proxysg-log-filter.conf':  '_internal/core/proxysg-log-filter.conf',
    'elk-health-monitor.sh':      '_internal/core/elk-health-monitor.sh',
    'elk-ops.sh':                 '_internal/core/elk-ops.sh',
    'elk-patch.sh':               '_internal/core/elk-patch.sh',
    'elk-oneclick-update.sh':     '_internal/core/elk-oneclick-update.sh',
    'elk-color.sh':               '_internal/core/elk-color.sh',
    'elk-report.sh':              '_internal/core/elk-report.sh',
    'elk-report-web.py':          '_internal/core/elk-report-web.py',
    'elk-tls-lib.sh':             '_internal/core/elk-tls-lib.sh',
    'proxysg-lib.sh':             '_internal/core/proxysg-lib.sh',
    'log-ingest-manager.sh':      '_internal/core/log-ingest-manager.sh',
    'custom-filter.example.conf': '_internal/examples/custom-filter.example.conf',
    'mapping.example.json':       '_internal/examples/mapping.example.json',
}
# 패치 파일/붙여넣기 명령에 쓰는 압축본(gzip+base64): 붙여넣는 분량을 줄이려고 정적 파일 3개만 압축해서 따로 내장한다.
PATCH_GZ = {
    'elk-patch.sh':            '_internal/core/elk-patch.sh',
    'proxysg-lib.sh':          '_internal/core/proxysg-lib.sh',
    'proxysg-log-filter.conf': '_internal/core/proxysg-log-filter.conf',
    'elk-report.sh':           '_internal/core/elk-report.sh',
    'elk-report-web.py':       '_internal/core/elk-report-web.py',
    'elk-tls-lib.sh':          '_internal/core/elk-tls-lib.sh',
}
# ZIP에만 들어가는 파일: 저장소 경로 -> 권한(8진수 문자열)
EXTRA = {
    'run-remote-deploy.cmd':                         '644',
    '_internal/tools/run-remote-deploy.ps1':         '644',
    '_internal/tools/open-config-gui.cmd':           '644',
    '_internal/tools/open-config-gui.sh':            '755',
    '_internal/tools/diagnose-logstash-version.sh':  '755',
    '_internal/docs/README.md':                      '644',
    '_internal/docs/CHANGELOG.md':                   '644',
    '_internal/docs/INSTALL_STEP_MAPPING.md':           '644',
    '_internal/docs/VERSION':                        '644',
    '_internal/examples/elk.env':                    '644',
    '_internal/examples/elk.env.example':            '644',
    '_internal/examples/elk-proxysg.env.example':        '644',
}
# SHA256SUMS.txt 에 넣지 않는 것(저장소 관리용 파일)
SUMS_SKIP = {'SHA256SUMS.txt', 'README.md', 'index.html', 'script.js', 'style.css', 'wizard-defaults.js', '.gitignore', '.gitattributes', '.nojekyll'}
SUMS_SKIP_DIRS = {'.git', '.github', 'tools'}


def b64(path):
    return base64.b64encode((ROOT / path).read_bytes()).decode()


def gz_b64(path, existing=None):
    """파일 내용이 그대로면 이미 들어 있는 압축본을 재사용한다. (zlib 버전이 달라도 --check 가 흔들리지 않도록)"""
    raw = (ROOT / path).read_bytes()
    if existing:
        try:
            if gzip.decompress(base64.b64decode(existing)) == raw:
                return existing
        except Exception:
            pass
    return base64.b64encode(gzip.compress(raw, 9, mtime=0)).decode()


def dumps(o):
    return json.dumps(o, ensure_ascii=False, separators=(',', ':'))


def find_obj(text, start_token):
    """'const NAME=' 뒤의 { ... } JSON 객체 범위를 돌려준다."""
    i = text.index(start_token)
    j = text.index('{', i)
    depth = 0; instr = False; esc = False; k = j
    while True:
        c = text[k]
        if instr:
            if esc: esc = False
            elif c == '\\': esc = True
            elif c == '"': instr = False
        else:
            if c == '"': instr = True
            elif c == '{': depth += 1
            elif c == '}':
                depth -= 1
                if depth == 0: break
        k += 1
    return j, k + 1


BUILD_RE = re.compile(r"(const WIZARD_BUILD=')([0-9a-f]{8}|[a-z]+(?:-[a-z]+){3}|BUILDSTAMP)(')")

# 사람이 기억하기 쉬운 빌드 이름. 파일 내용의 SHA-256에서 각 단어를 결정하므로
# 같은 파일은 항상 같은 이름이고, 파일이 바뀌면 일반적으로 다른 이름이 됩니다.
BUILD_ADJ = (
    'bright','calm','clear','cool','fresh','gentle','happy','kind',
    'light','lucky','merry','neat','quick','quiet','ready','safe',
    'sharp','simple','smart','soft','steady','sunny','swift','warm',
    'bold','clean','crisp','fair','fine','pure','solid','wise',
)
BUILD_NOUN = (
    'river','forest','mountain','ocean','sky','cloud','star','moon',
    'sun','field','garden','maple','pine','stone','bridge','road',
    'path','hill','lake','spring','harbor','island','meadow','valley',
    'breeze','dawn','wave','rain','snow','leaf','tree','bird',
)


def _build_words(base):
    d = hashlib.sha256(base.encode('utf-8')).digest()
    # 32 x 32 x 32 x 32 = 1,048,576개의 조합.
    return f'{BUILD_ADJ[d[0] & 31]}-{BUILD_NOUN[d[1] & 31]}-{BUILD_ADJ[d[2] & 31]}-{BUILD_NOUN[d[3] & 31]}'


def stamp(text):
    """Wizard 파일의 빌드 이름을 쉬운 영단어 4개로 자동 생성한다.
    화면 왼쪽 아래에 표시되어 수정본 반영 여부(캐시/배포 지연)를 확인하는 용도다."""
    if not BUILD_RE.search(text):
        if re.search(r"const WIZARD_BUILD='[^']*'", text):
            text=re.sub(r"const WIZARD_BUILD='[^']*'", "const WIZARD_BUILD='BUILDSTAMP'", text, count=1)
        else:
            raise SystemExit('config-wizard.html 에 const WIZARD_BUILD 가 없습니다.')
    base = BUILD_RE.sub(r"\1BUILDSTAMP\3", text)
    # Break the cycle: version.json contains the generated build, and is itself
    # bundled as base64 inside PACKAGE_EXTRA. Exclude ONLY that encoded copy
    # from the build fingerprint, while keeping it in the downloadable package.
    marker = 'const PACKAGE_EXTRA='
    if marker in base:
        start = base.index(marker) + len(marker)
        extra, size = json.JSONDecoder().raw_decode(base[start:])
        if 'version.json' in extra:
            ent = extra['version.json']
            if isinstance(ent, dict):
                ent = dict(ent)
                ent['b64'] = '__VERSION_JSON_BUILD_EXCLUDED__'
            else:
                ent = '__VERSION_JSON_BUILD_EXCLUDED__'
            extra['version.json'] = ent
            base = base[:start] + dumps(extra) + base[start+size:]
    name = _build_words(base)
    return BUILD_RE.sub(lambda m: m.group(1) + name + m.group(3), text)



# Register the storage-mode field in the generated engine's canonical DATA schema.
# This is deliberately independent of INDEX_MODE (daily/rollover/plain).
DB_MODE_UI = r'''
/* ELK-DB-MODE-BEGIN */
(function(){
'use strict';
if(typeof DATA==='undefined'||typeof VM==='undefined'||typeof values==='undefined'||typeof renderMain!=='function')return;
const key='ES_INDEX_MODE';
const choices={standard:'Standard',logsdb:'LogsDB',logsdb_columnar:'LogsDB Columnar'};
if(!VM[key])return;
const getMode=()=>String(values[key]??'')||VM[key].default;
function moveToAdmin(card){
 const main=document.getElementById('main');
 const section=main?.querySelector('.stageRequired:not(.deploySection)');
 const grid=section?.querySelector('.requiredFields')||section?.querySelector('.fields');
 if(!grid)return false;
 if(card.parentElement!==grid){
   grid.prepend(card);
   const count=section.querySelector('.stageReqCount');
   if(count)count.textContent=count.textContent.replace(/\d+/,n=>String(Number(n)+1));
 }
 card.classList.add('adminfield');
 return true;
}
function addDbMode(){
 if(typeof mode==='undefined'||!['simple','advanced'].includes(mode))return;
 // The schema renders the normal Elasticsearch field. Never inject it on the OS/spec page.
 const native=document.querySelector('.field[data-card="'+key+'"]');
 if(native){
   const control=native.querySelector('select,input');
   if(control){control.required=false;control.removeAttribute('aria-required');}
   native.querySelectorAll('.reqtag').forEach(tag=>{if(tag.textContent.includes('필수'))tag.remove();});
   moveToAdmin(native);
   return;
 }
 if((typeof query!=='undefined'&&query)||document.getElementById('elkDbModeBox'))return;
 // Some quick-mode layouts only render a fixed subset of the schema.
 // Use an actual Elasticsearch basic setting as the anchor, not a step number.
 const anchor=['ES_CLUSTER_NAME','ES_NETWORK_HOST','ES_HTTP_PORT','ES_PATH_DATA','ES_NODE_NAME']
   .map(k=>document.querySelector('.field[data-card="'+k+'"]')).find(Boolean);
 if(!anchor)return;
 const box=document.createElement('section');
 box.id='elkDbModeBox';box.className='field';
 box.style.cssText='padding:14px;border:1px solid var(--line,#85919d);border-radius:10px';
 const label=document.createElement('label');
 label.htmlFor='elkDbModeSelect';label.textContent='Elasticsearch DB 종류';label.style.fontWeight='700';
 const select=document.createElement('select');
 select.id='elkDbModeSelect';
 select.style.cssText='display:block;width:100%;margin:8px 0';
 for(const [value,name] of Object.entries(choices)){
   const opt=document.createElement('option');opt.value=value;opt.textContent=name+(value==='logsdb_columnar'?' (신규 기본값)':'');select.appendChild(opt);
 }
 select.value=Object.prototype.hasOwnProperty.call(choices,getMode())?getMode():'';
 const desc=document.createElement('div');desc.style.cssText='font-size:12px;line-height:1.6';
 const selected=getMode();
 desc.textContent=Object.prototype.hasOwnProperty.call(choices,selected)?
   '현재 선택: '+choices[selected]+' (index.mode='+selected+'). '+({
     standard:'기존 방식. 검색 및 매핑 호환성 중심.',
     logsdb:'로그 저장·압축 최적화.',
     logsdb_columnar:'컬럼 기반 로그 저장. Elasticsearch 9.5 이상 (9.5 Technical Preview); 기존 인덱스는 변경하지 않습니다.'
   })[selected]:'DB 종류를 선택하세요.';
 select.addEventListener('change',()=>{values[key]=select.value;renderMain();});
 box.append(label,select,desc);if(!moveToAdmin(box))anchor.insertAdjacentElement('beforebegin',box);
}
const previous=renderMain;
renderMain=function(){const result=previous.apply(this,arguments);addDbMode();return result;};
if(typeof applyLegacyEnv==='function'){
 const oldImport=applyLegacyEnv;
 applyLegacyEnv=function(o){
   const result=oldImport.apply(this,arguments);
   // A configuration exported before this feature used Standard.
   if(o&&typeof o==='object'&&!Object.prototype.hasOwnProperty.call(o,key))values[key]='standard';
   return result;
 };
}
if(typeof validationErrors==='function'){
 const beforeValidation=validationErrors;
 validationErrors=function(){
   const errors=beforeValidation.apply(this,arguments);
   if(String(values.INSTALL_ELASTICSEARCH)!=='false'&&getMode()==='logsdb_columnar'){
     const m=String(values.ELASTIC_VERSION||'').match(/^(\d+)\.(\d+)/);
     if(m&&(Number(m[1])<9||(Number(m[1])===9&&Number(m[2])<5)))errors.push('LogsDB Columnar는 Elasticsearch 9.5.0 이상이 필요합니다. DB 종류 또는 버전을 변경하세요.');
   }
   return errors;
 };
}
renderMain();
})();
/* ELK-DB-MODE-END */
'''


def sync_db_mode(text):
    j, k = find_obj(text, 'const DATA=')
    data = json.loads(text[j:k])
    key = 'ES_INDEX_MODE'
    meta = next((v for v in data['vars'] if v['key'] == key), None)
    if meta is None:
        pos = next(i for i, v in enumerate(data['vars']) if v['key'] == 'INDEX_MODE')
        old = data['vars'][pos]
        meta = {'key': key, 'default': 'logsdb_columnar', 'label': 'Elasticsearch DB 종류',
                'help': 'Standard(기존 방식) / LogsDB(로그 최적화) / LogsDB Columnar(신규 기본값, 9.5 이상, 9.5 Technical Preview). 새 인덱스에만 적용됩니다.',
                'section': old.get('section', 'Index'), 'secret': False,
                'select': ['standard', 'logsdb', 'logsdb_columnar']}
        data['vars'].insert(pos + 1, meta)
    # Keep this as an Elasticsearch basic setting; administrator review is not a required-value constraint.
    es_meta = next(v for v in data['vars'] if v['key'] == 'ES_CLUSTER_NAME')
    meta.update(label='Elasticsearch DB 종류', section=es_meta.get('section', 'Elasticsearch'),
                default='logsdb_columnar')
    meta.pop('required', None)
    data['vars'].remove(meta)
    data['vars'].insert(data['vars'].index(es_meta), meta)
    def remove_old_locations(node):
        if isinstance(node, dict):
            for name, value in node.items():
                if name == 'vars' and isinstance(value, list) and key in value:
                    value[:] = [item for item in value if item != key]
                else:
                    remove_old_locations(value)
        elif isinstance(node, list):
            for item in node:
                remove_old_locations(item)
    remove_old_locations(data)
    # Locate Elasticsearch pages from their own settings rather than fixed step numbers.
    anchors = ('ES_CLUSTER_NAME', 'ES_NETWORK_HOST', 'ES_HTTP_PORT', 'ES_PATH_DATA', 'ES_NODE_NAME')
    def place_in_steps(node):
        if isinstance(node, dict):
            fields = node.get('vars')
            if isinstance(fields, list) and not node.get('kind'):
                title = str(node.get('title', '')).lower()
                if 'elasticsearch' in title and any(a in fields for a in anchors):
                    fields.insert(min(fields.index(a) for a in anchors if a in fields), key)
                    return
            for name, value in node.items():
                if name != 'vars':
                    place_in_steps(value)
        elif isinstance(node, list):
            for item in node:
                place_in_steps(item)
    # Advanced and quick/simple groups both live in DATA; avoid unrelated patch/inspection schemas.
    for name, group in data.items():
        if name not in ('vars', 'patch', 'inspect'):
            place_in_steps(group)
    if not any(key in step.get('vars', []) for step in data['advanced']):
        raise SystemExit('Elasticsearch basic step not found for ES_INDEX_MODE')
    text = text[:j] + dumps(data) + text[k:]
    if WIZ.suffix == '.js':
        text = re.sub(r'\n?/\* ELK-DB-MODE-BEGIN \*/.*?/\* ELK-DB-MODE-END \*/\n?', '\n', text, flags=re.S)
        text = text.rstrip() + '\n' + DB_MODE_UI.strip() + '\n'
    return text


def build(text):
    text = sync_db_mode(text)
    # Wizard's bundled field defaults must agree with wizard-defaults.js.
    # Otherwise a disabled Cloud section can still export API_ENABLED=true.
    for key in ('PROXYSG_CLOUD_API_ENABLED', 'PROXYSG_CLOUD_API_INSECURE'):
        pattern = rf'({key}\s*:\s*)true\b'
        text = re.sub(pattern, r'\1false', text)
    # 1) 단일 설치 파일에 내장되는 파일
    j, k = find_obj(text, 'const EMBEDDED_FILES=')
    current = json.loads(text[j:k])
    updated = {n: b64(p) if (ROOT / p).is_file() else current[n] for n,p in EMBEDDED.items() if (ROOT / p).is_file() or n in current}
    for n,raw in current.items():
        updated.setdefault(n, raw)
    text = text[:j] + dumps(updated) + text[k:]
    # 1-1) 패치 도구 압축본
    j, k = find_obj(text, 'const PATCH_GZ=')
    try:
        cur = json.loads(text[j:k])
    except Exception:
        cur = {}
    updated = {n: gz_b64(p, cur.get(n)) if (ROOT / p).is_file() else cur[n] for n,p in PATCH_GZ.items() if (ROOT / p).is_file() or n in cur}
    for n,raw in cur.items():
        updated.setdefault(n, raw)
    text = text[:j] + dumps(updated) + text[k:]
    # 2) ZIP 경로 매핑
    j, k = find_obj(text, 'const EMBEDDED_PATHS=')
    old_paths = json.loads(text[j:k])
    old_paths.update(EMBEDDED)
    text = text[:j] + dumps(old_paths) + text[k:]
    # 3) ZIP 전용 추가 파일
    a = text.index('/*PKG-BEGIN*/') + len('/*PKG-BEGIN*/')
    z = text.index('/*PKG-END*/')
    old_extra = {}
    match = re.search(r'const PACKAGE_EXTRA=(\{.*?\});', text[a:z], re.S)
    if match:
        old_extra = json.loads(match.group(1))
    for p,m in EXTRA.items():
        if (ROOT / p).is_file():
            old_extra[p]={'b64':b64(p),'mode':m}
    # Supplemental runtime release files must also be bundled.
    for p in ('version.json', 'guide-install.html', 'guide-adopt.html', 'guide-upgrade.html'):
        if (ROOT / p).is_file():
            old_extra[p]={'b64':b64(p),'mode':'644'}
    text = text[:a] + 'const PACKAGE_EXTRA=' + dumps(old_extra) + ';' + text[z:]
    return stamp(text)


def sums():
    lines = []
    for p in sorted(ROOT.rglob('*')):
        if not p.is_file():
            continue
        rel = p.relative_to(ROOT)
        if rel.parts[0] in SUMS_SKIP_DIRS or (len(rel.parts) == 1 and rel.name in SUMS_SKIP):
            continue
        lines.append(f"{hashlib.sha256(p.read_bytes()).hexdigest()}  ./{rel.as_posix()}")
    return '\n'.join(lines) + '\n'


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--check', action='store_true')
    ap.add_argument('--extract-js')
    a = ap.parse_args()
    cur = WIZ.read_text(encoding='utf-8')
    if a.extract_js:
        Path(a.extract_js).write_text(cur if WIZ.suffix == '.js' else re.search(r'<script>(.*?)</script>', cur, re.S).group(1), encoding='utf-8')
        return 0
    new = build(cur)
    if a.check:
        bad = []
        if new != cur:
            bad.append(f'{WIZ.relative_to(ROOT)} (내장 사본이 저장소 파일과 다릅니다)')
        s = ROOT / 'SHA256SUMS.txt'
        # SHA256SUMS 는 갱신된 Wizard 기준으로 계산해야 하므로 임시로 덮어써서 비교
        if new != cur:
            WIZ.write_text(new, encoding='utf-8', newline='')
        expected = sums()
        if new != cur:
            WIZ.write_text(cur, encoding='utf-8', newline='')
        if not s.exists() or s.read_text(encoding='utf-8') != expected:
            bad.append('SHA256SUMS.txt')
        if bad:
            print('동기화 필요: ' + ', '.join(bad) + '\n  -> python3 tools/sync_wizard.py 를 실행한 뒤 커밋하세요.')
            return 1
        print('OK: Wizard 내장 사본과 SHA256SUMS.txt가 저장소와 일치합니다.')
        return 0
    if new != cur:
        WIZ.write_text(new, encoding='utf-8', newline='')
    (ROOT / 'SHA256SUMS.txt').write_text(sums(), encoding='utf-8', newline='')
    print(f"동기화 완료: 내장 {len(EMBEDDED)}개 + ZIP 추가 {len(EXTRA)}개, SHA256SUMS.txt 갱신")
    return 0


if __name__ == '__main__':
    sys.exit(main())
