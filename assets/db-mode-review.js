/* Keep the DB mode in the Elasticsearch administrator review group.
 * Operates on the existing native field: never duplicates its input or state.
 * Observe the DOM because the Wizard and its extensions can redraw asynchronously.
 */
(function(){
 'use strict';
 const main=document.getElementById('main');
 if(!main)return;
 const key='ES_INDEX_MODE';
 const fieldFor=k=>main.querySelector('.field[data-card="'+k+'"]')||
   main.querySelector('[data-k="'+k+'"]')?.closest('.field')||
   Array.from(main.querySelectorAll('.field .key')).find(el=>el.textContent.trim()===k)?.closest('.field');
 function review(){
   const card=fieldFor(key)||main.querySelector('#elkDbModeBox');
   if(!card)return;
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
   // Keep the underlying option values intact; only improve visible labels.
   const names={standard:'Standard',logsdb:'LogsDB',logsdb_columnar:'LogsDB Columnar'};
   for(const opt of card.querySelectorAll('select option')){
     const label=names[opt.value];
     if(label&&opt.textContent!==label)opt.textContent=label;
   }
 }
 let queued=false;
 function schedule(){
   if(queued)return;
   queued=true;
   queueMicrotask(()=>{queued=false;review();});
 }
 new MutationObserver(schedule).observe(main,{childList:true,subtree:true,characterData:true});
 review();
})();
