(()=>{'use strict';
 const wrap=document.querySelector('.products-nav'),toggle=document.getElementById('products-toggle'),drop=document.getElementById('product-dropdown');
 if(wrap){const set=open=>{drop.hidden=!open;toggle.setAttribute('aria-expanded',String(open))};let timer;
 wrap.addEventListener('pointerenter',e=>{if(e.pointerType==='mouse'&&matchMedia('(min-width:781px)').matches){clearTimeout(timer);set(true)}});
 wrap.addEventListener('pointerleave',()=>{timer=setTimeout(()=>{if(!wrap.contains(document.activeElement))set(false)},150)});
 toggle.addEventListener('click',()=>set(drop.hidden));wrap.addEventListener('focusout',()=>setTimeout(()=>{if(!wrap.contains(document.activeElement))set(false)},0));
 document.addEventListener('click',e=>{if(!wrap.contains(e.target))set(false)});wrap.addEventListener('keydown',e=>{if(e.key==='Escape'){set(false);toggle.focus()}if(e.key==='ArrowDown'&&e.target===toggle){e.preventDefault();set(true);drop.querySelector('a').focus()}});
 }
 const screen=document.createElement('dialog');screen.className='screenshot-dialog';screen.setAttribute('aria-labelledby','screenshot-title');screen.innerHTML='<header><h2 id="screenshot-title"></h2><button>Close</button></header><img alt="">';document.body.append(screen);screen.querySelector('button').onclick=()=>screen.close();
 document.querySelectorAll('[data-screenshot]').forEach(b=>b.addEventListener('click',()=>{screen.querySelector('h2').textContent=b.dataset.caption;const img=screen.querySelector('img');img.src=b.dataset.screenshot;img.alt=b.dataset.caption;screen.showModal()}));
 if(new URLSearchParams(location.search).get('demo')==='1')document.querySelectorAll('a[href]').forEach(a=>{const u=new URL(a.href);if(u.origin===location.origin&&/\.html$/.test(u.pathname)){u.searchParams.set('demo','1');a.href=u.href}});
})();
