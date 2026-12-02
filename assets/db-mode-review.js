/* Keep the DB mode in the Elasticsearch administrator review group.
 * Operates on the existing native field: never duplicates its input or state.
 * Observe the DOM because the Wizard and its extensions can redraw asynchronously.
 */
(function(){
 'use strict';
 const main=document.getElementById('main');
 if(!main)return;
 const key='ES_INDEX_MODE';
 const names={standard:'Standard',logsdb:'LogsDB',logsdb_columnar:'LogsDB Columnar'};
 const minColumnar='9.5.0';
 function versionSupport(raw){
   const m=String(raw??'').trim().match(/^(\d+)\.(\d+)(?:\.(\d+))?$/);
   if(!m)return null;
   return Number(m[1])>9||(Number(m[1])===9&&Number(m[2])>=5);
 }
 function selectedVersion(){
   return typeof values!=='undefined'?String(values.ELASTIC_VERSION??'').trim():'';
 }
 function reconcileMode(){
   if(typeof values==='undefined')return false;
   // A deliberate downgrade changes an unsupported columnar choice to LogsDB.
   // Never overwrite an explicit Standard or LogsDB choice on upgrade.
   if(versionSupport(selectedVersion())===false&&values[key]==='logsdb_columnar'){
     values[key]='logsdb';return true;
   }
   return false;
 }
 function updateOptions(card){
   const select=card.querySelector('select');
   if(!select)return;
   const supported=versionSupport(selectedVersion());
   for(const opt of select.options){
     if(!Object.prototype.hasOwnProperty.call(names,opt.value))continue;
     const disabled=opt.value==='logsdb_columnar'&&supported!==true;
     if(opt.disabled!==disabled)opt.disabled=disabled;
     const label=names[opt.value]+(disabled?' (9.5 이상 필요)':'');
     if(opt.textContent!==label)opt.textContent=label;
   }
   if(typeof values!=='undefined'&&values[key]&&select.value!==values[key])select.value=values[key];
 }
 function compare(card){
   let panel=card.querySelector('.elk-db-compare');
   if(!panel){
     panel=document.createElement('div');
     panel.className='elk-db-compare';
     panel.innerHTML='<div class="elk-db-version-note" role="status"></div><div class="elk-db-compare-title">DB 종류별 비교</div>'+
     '<div class="elk-db-compare-scroll"><table><thead><tr><th>구분</th><th data-db="standard">Standard</th><th data-db="logsdb">LogsDB</th><th data-db="logsdb_columnar">LogsDB Columnar</th></tr></thead><tbody>'+
     '<tr><th>지원 버전</th><td>9.x 전체</td><td>9.x 전체<br>8.17부터 정식 지원</td><td>9.5 이상<br>9.5 Technical Preview</td></tr>'+
     '<tr><th>저장 구조</th><td>원본 JSON + 역색인 + Doc values</td><td>로그 정렬·고압축, 역색인 유지</td><td>필드별 컬럼 저장, message 역색인 유지</td></tr>'+
     '<tr><th>디스크 사용량</th><td>기준</td><td>절감</td><td>추가 절감 기대</td></tr>'+
     '<tr><th>검색 / 분석</th><td>범용 검색·필터</td><td>로그 검색·집계 균형</td><td>집계·분석 중심, 일부 필드 검색/매핑 제약</td></tr>'+
     '<tr><th>권장 환경</th><td>기존 호환성 우선</td><td>안정적인 대량 로그 운영</td><td>장기 보관·저장 효율 우선, 사전 검증</td></tr>'+
     '</tbody></table></div><div class="elk-db-compare-foot">압축 효과와 성능은 로그 구조·매핑·라이선스에 따라 달라집니다. 새 인덱스에만 적용되며 기존 인덱스는 변환하지 않습니다. <a href="https://www.elastic.co/docs/manage-data/data-store/data-streams/logs-data-stream" target="_blank" rel="noopener noreferrer">Elastic 공식 문서</a></div>';
     // Avoid expanding/collapsing the native field when interacting with the comparison.
     panel.addEventListener('click',e=>e.stopPropagation());
     card.appendChild(panel);
   }
   const raw=selectedVersion(),supported=versionSupport(raw);
   const note=panel.querySelector('.elk-db-version-note');
   const status=raw?'선택한 Elastic 버전: '+raw:'Elastic 버전 미확인';
   const message=status+' · '+(supported===true?'LogsDB Columnar 선택 가능':supported===false?'LogsDB Columnar 사용 불가 (9.5.0 이상 필요). 기존 Columnar 선택은 LogsDB로 변경됩니다.':'버전을 확인하기 전에는 LogsDB Columnar를 선택할 수 없습니다.');
   if(note.textContent!==message)note.textContent=message;
   note.classList.toggle('unsupported',supported!==true);
   const current=typeof values!=='undefined'?values[key]:card.querySelector('select')?.value;
   panel.querySelectorAll('[data-db]').forEach(th=>{
     th.classList.toggle('selected',th.dataset.db===current);
     th.classList.toggle('unavailable',th.dataset.db==='logsdb_columnar'&&supported!==true);
   });
 }
 const style=document.createElement('style');
 style.textContent='.elk-db-compare{margin-top:10px;font-size:11.5px;line-height:1.5;cursor:default;min-width:0}.elk-db-version-note{padding:7px 9px;border:1px solid #a7d5bc;border-radius:7px;background:#effaf3;color:#166534;margin-bottom:9px;font-weight:700}.elk-db-version-note.unsupported{border-color:#f2c782;background:#fff7e8;color:#92400e}.elk-db-compare-title{font-weight:800;margin-bottom:5px}.elk-db-compare-scroll{overflow-x:auto}.elk-db-compare table{border-collapse:collapse;width:100%;min-width:400px;table-layout:fixed}.elk-db-compare th,.elk-db-compare td{border:1px solid #e2e8f0;padding:6px;vertical-align:top;overflow-wrap:anywhere;text-align:left}.elk-db-compare thead th{background:#f1f5f9;color:#334155}.elk-db-compare tbody th{background:#f8fafc;width:20%;font-weight:700}.elk-db-compare th.selected{background:#e0f2fe;color:#075985}.elk-db-compare th.unavailable{background:#e5e7eb;color:#6b7280}.elk-db-compare-foot{margin-top:7px;color:#64748b}.field:has(>.elk-db-compare){min-width:0}';
 document.head.appendChild(style);
 // Reconcile state before generating any env/script, including after import or reset.
 if(typeof renderMain==='function'){
   const previous=renderMain;
   renderMain=function(){reconcileMode();return previous.apply(this,arguments);};
 }
 if(typeof validationErrors==='function'){
   const previous=validationErrors;
   validationErrors=function(){
     reconcileMode();
     const errors=previous.apply(this,arguments);
     if(typeof values!=='undefined'&&values[key]==='logsdb_columnar'&&versionSupport(selectedVersion())!==true){
       errors.push('LogsDB Columnar는 Elasticsearch 9.5.0 이상 버전을 지정해야 사용할 수 있습니다.');
     }
     return errors;
   };
 }
 const fieldFor=k=>main.querySelector('.field[data-card="'+k+'"]')||
   main.querySelector('[data-k="'+k+'"]')?.closest('.field')||
   Array.from(main.querySelectorAll('.field .key')).find(el=>el.textContent.trim()===k)?.closest('.field');
 function review(){
   reconcileMode();
   const card=fieldFor(key)||main.querySelector('#elkDbModeBox');
   if(!card)return;
   updateOptions(card);
   compare(card);
   // Clear the old release's explicit required flag even when the browser cached it.
   for(const el of card.querySelectorAll('select,input')){
     if(el.required)el.required=false;
     if(el.hasAttribute('aria-required'))el.removeAttribute('aria-required');
   }
   for(const tag of card.querySelectorAll('.reqtag')){
     if(/필수/.test(tag.textContent))tag.remove();
   }
   for(const lab of card.querySelectorAll('label')){
     const walk=document.createTreeWalker(lab,NodeFilter.SHOW_TEXT);
     let node;
     while((node=walk.nextNode())){
       const clean=node.nodeValue.replace(/\s*\(필수\)/g,'');
       if(clean!==node.nodeValue)node.nodeValue=clean;
     }
   }
   // On both quick and advanced Elasticsearch pages, the elastic password
   // already belongs to the existing administrator section. Reuse that exact
   // container (including its responsive grid) rather than guessing a step.
   const password=fieldFor('ELASTIC_PASSWORD');
   const sections=Array.from(main.querySelectorAll('.stageRequired:not(.deploySection)'));
   let section=password?.closest('.stageRequired:not(.deploySection)');
   if(!section){
     section=sections.find(el=>el.textContent.includes('ELASTIC_PASSWORD'));
   }
   if(!section){
     const esHeading=Array.from(main.querySelectorAll('h1,h2,h3,.stageTitle,.stepTitle'))
       .some(el=>/^\s*(?:\d+[A-Z]?\.\s*)?Elasticsearch(?:\s|$)/i.test(el.textContent));
     if(esHeading&&sections.length===1)section=sections[0];
   }
   if(!section)return;
   const grid=(password&&section.contains(password)?password.parentElement:null)||
     section.querySelector('.requiredFields,.fields')||
     section.querySelector('.field')?.parentElement;
   if(!grid||!section.contains(grid))return;
   if(!card.classList.contains('adminfield'))card.classList.add('adminfield');
   if(card.parentElement!==grid){
     grid.appendChild(card);
     const count=section.querySelector('.stageReqCount');
     if(count)count.textContent=count.textContent.replace(/\d+/,n=>String(Number(n)+1));
   }
 }
 let queued=false;
 function schedule(){
   if(queued)return;
   queued=true;
   queueMicrotask(()=>{queued=false;review();});
 }
 new MutationObserver(schedule).observe(main,{childList:true,subtree:true,characterData:true});
 main.addEventListener('change',schedule);
 main.addEventListener('input',schedule);
 review();
})();
