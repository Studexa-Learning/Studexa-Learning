import {api,demo} from './api.mjs?v=4';
const reduce=matchMedia('(prefers-reduced-motion: reduce)'),pointer=matchMedia('(hover: hover) and (pointer: fine)');
// Transform the image, not its hit area, to avoid cursor jitter.
for(const stage of document.querySelectorAll('[data-tilt]')){
 let frame=0,last;
 const reset=()=>{cancelAnimationFrame(frame);frame=0;stage.classList.remove('is-hovered');for(const p of ['--rx','--ry','--mx','--my'])stage.style.removeProperty(p)};
 stage.addEventListener('pointermove',e=>{if(reduce.matches||!pointer.matches||e.pointerType!=='mouse')return;last={x:e.clientX,y:e.clientY};if(frame)return;frame=requestAnimationFrame(()=>{frame=0;const r=stage.getBoundingClientRect(),x=Math.max(0,Math.min(1,(last.x-r.left)/r.width)),y=Math.max(0,Math.min(1,(last.y-r.top)/r.height));stage.classList.add('is-hovered');stage.style.setProperty('--rx',((.5-y)*5).toFixed(2)+'deg');stage.style.setProperty('--ry',((x-.5)*6).toFixed(2)+'deg');stage.style.setProperty('--mx',x*100+'%');stage.style.setProperty('--my',y*100+'%')})});
 stage.addEventListener('pointerleave',reset);stage.addEventListener('pointercancel',reset);stage.addEventListener('blur',reset,true);reduce.addEventListener('change',reset);pointer.addEventListener('change',reset);
}
if(!reduce.matches&&'IntersectionObserver' in window){document.documentElement.classList.add('motion-ready');const observer=new IntersectionObserver(items=>{for(const item of items)if(item.isIntersecting){item.target.classList.add('revealed');observer.unobserve(item.target)}},{threshold:.08});document.querySelectorAll('.reveal').forEach(el=>observer.observe(el));reduce.addEventListener('change',()=>{if(reduce.matches){observer.disconnect();document.documentElement.classList.remove('motion-ready')}})}
const tabs=[...document.querySelectorAll('[data-showcase]')];
function choose(tab,focus=false){for(const t of tabs){const active=t===tab;t.setAttribute('aria-selected',String(active));t.tabIndex=active?0:-1;document.getElementById(t.getAttribute('aria-controls')).hidden=!active}if(focus)tab.focus()}
tabs.forEach((tab,i)=>{tab.onclick=()=>choose(tab);tab.onkeydown=e=>{let n;if(e.key==='ArrowRight')n=(i+1)%tabs.length;if(e.key==='ArrowLeft')n=(i+tabs.length-1)%tabs.length;if(e.key==='Home')n=0;if(e.key==='End')n=tabs.length-1;if(n!==undefined){e.preventDefault();choose(tabs[n],true)}}});
const bar=document.getElementById('announcement');
if(bar)api('announcement_get').then(a=>{if(!a?.visible||!a.text?.trim())return;document.getElementById('announcement-text').textContent=a.text;const link=document.getElementById('announcement-link');if(a.url&&a.label){try{const u=new URL(a.url,location.href);if(['https:','http:'].includes(u.protocol)){if(demo&&u.origin===location.origin)u.searchParams.set('demo','1');link.href=u.href;link.textContent=a.label;link.hidden=false}}catch{}}bar.hidden=false;document.getElementById('announcement-close').onclick=()=>{bar.hidden=true}}).catch(()=>{});
