// Opens and closes the full-screen menu (the three-line button).
(function(){
  var btn=document.querySelector('.menu-btn'),panel=document.getElementById('site-menu'),root=document.documentElement;
  if(!btn||!panel)return;
  // Give each menu item a plain copy and a coloured copy laid on top, so hovering can reveal the colour.
  panel.querySelectorAll('.wrap a').forEach(function(a){
    var t=a.textContent;a.textContent='';
    var w=document.createElement('span');w.className='t';
    var r=document.createElement('span');r.className='r';r.textContent=t;
    var i=document.createElement('span');i.className='i';i.textContent=t;i.setAttribute('aria-hidden','true');
    w.appendChild(r);w.appendChild(i);a.appendChild(w);
    // The colour spreads out from wherever the mouse enters the word, and shrinks back to where it leaves.
    function spot(e){
      var b=w.getBoundingClientRect();
      var x=Math.min(100,Math.max(0,(e.clientX-b.left)/b.width*100));
      i.style.transition='none';
      i.style.setProperty('--x',x+'%');
      i.getBoundingClientRect();
      i.style.transition='';
    }
    a.addEventListener('pointerenter',function(e){if(e.pointerType!=='mouse')return;spot(e);a.classList.add('lit')});
    a.addEventListener('pointerleave',function(e){
      if(!a.classList.contains('lit'))return;
      var b=w.getBoundingClientRect();
      i.style.setProperty('--x',Math.min(100,Math.max(0,(e.clientX-b.left)/b.width*100))+'%');
      a.classList.remove('lit');
    });
  });
  // Centre the colour circle on the button, sized to reach the far corner of the screen.
  function place(){
    var b=btn.getBoundingClientRect(),x=b.left+b.width/2,y=b.top+b.height/2,
        w=window.innerWidth,h=window.innerHeight,
        // 1.3 times the distance to the far corner: the extra outer band is where the colour fades away softly.
        r=Math.hypot(Math.max(x,w-x),Math.max(y,h-y))*1.3;
    panel.style.setProperty('--mx',x+'px');
    panel.style.setProperty('--my',y+'px');
    panel.style.setProperty('--md',Math.ceil(r*2+4)+'px');
    // Size of the small hover preview of the bloom (about 56px across), as a fraction of the full circle.
    panel.style.setProperty('--ps',(56/Math.ceil(r*2+4)).toFixed(4));
  }
  place();
  window.addEventListener('resize',place);
  // Re-measure when the mouse reaches the button, in case the page has scrolled.
  btn.addEventListener('pointerenter',place);
  function setOpen(open){
    if(open)place();
    root.classList.toggle('menu-open',open);
    btn.setAttribute('aria-expanded',open?'true':'false');
  }
  btn.addEventListener('click',function(){setOpen(btn.getAttribute('aria-expanded')!=='true')});
  document.addEventListener('keydown',function(e){
    if(btn.getAttribute('aria-expanded')!=='true')return;
    if(e.key==='Escape'){setOpen(false);btn.focus();return}
    // Keep keyboard focus inside the open menu.
    if(e.key==='Tab'){
      var links=panel.querySelectorAll('a'),last=links[links.length-1];
      if(!e.shiftKey&&document.activeElement===last){e.preventDefault();btn.focus()}
      else if(e.shiftKey&&document.activeElement===btn){e.preventDefault();last.focus()}
    }
  });
})();

/* Performances page: the Upcoming / Past buttons show one list and hide the other, fading the old list out and the new one in (instant if the visitor's device asks for reduced motion). Opening the page with #past in the address shows the past list. */
(function(){
  var btns=document.querySelectorAll('.filter-btn');
  if(!btns.length)return;
  var FADE=250,timer=null,current=null;
  var reduce=window.matchMedia&&window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  function panel(which){
    for(var i=0;i<btns.length;i++)if(btns[i].getAttribute('data-show')===which)return document.getElementById(btns[i].getAttribute('aria-controls'));
  }
  function setButtons(which){
    btns.forEach(function(b){b.setAttribute('aria-pressed',b.getAttribute('data-show')===which?'true':'false')});
  }
  function swap(which){
    btns.forEach(function(b){
      var p=document.getElementById(b.getAttribute('aria-controls'));
      p.hidden=b.getAttribute('data-show')!==which;
      p.classList.remove('is-faded');
    });
  }
  function show(which,animate){
    if(which===current)return;
    var old=current?panel(current):null;
    current=which;
    setButtons(which);
    clearTimeout(timer);
    if(!animate||reduce||!old){swap(which);return}
    old.classList.add('is-faded');
    timer=setTimeout(function(){
      var next=panel(which);
      swap(which);
      next.classList.add('is-faded');
      void next.offsetWidth;
      next.classList.remove('is-faded');
    },FADE);
  }
  btns.forEach(function(b){b.addEventListener('click',function(){show(b.getAttribute('data-show'),true)})});
  show(location.hash==='#past'?'past':'upcoming',false);
})();

/* Media Kit page: tapping a photo opens it large over the page, with arrows to move between photos (or swipe on a phone), a close button, and a Download button for the full-resolution file. Escape closes it; the left and right arrow keys move between photos. */
(function(){
  var links=document.querySelectorAll('.gallery a');
  if(!links.length||!window.HTMLDialogElement)return;
  var svg=function(d){return '<svg width="28" height="28" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.2" aria-hidden="true"><path d="'+d+'"/></svg>'};
  var dlg=document.createElement('dialog');
  dlg.className='lightbox';
  dlg.setAttribute('aria-label','Photo viewer');
  dlg.innerHTML='<div class="lb-stage"><img alt=""></div>'+
    '<div class="lb-bar"><span class="lb-credit">photo: Matthew Andrews</span><span class="lb-count" aria-live="polite"></span><a class="btn lb-dl" download>Download</a></div>'+
    '<button type="button" class="lb-prev" aria-label="Previous photo">'+svg('M15 4 7 12l8 8')+'</button>'+
    '<button type="button" class="lb-next" aria-label="Next photo">'+svg('M9 4l8 8-8 8')+'</button>'+
    '<button type="button" class="lb-close" aria-label="Close">'+svg('M5 5l14 14M19 5 5 19')+'</button>';
  document.body.appendChild(dlg);
  var img=dlg.querySelector('.lb-stage img'),count=dlg.querySelector('.lb-count'),dl=dlg.querySelector('.lb-dl'),i=0,opener=null;
  function show(n){
    i=(n+links.length)%links.length;
    var a=links[i];
    img.classList.add('loading');
    img.onload=function(){img.classList.remove('loading')};
    img.src=a.getAttribute('href');
    img.alt=a.querySelector('img').alt;
    count.textContent=(i+1)+' / '+links.length;
    dl.href=a.getAttribute('data-download');
    dl.setAttribute('download',a.getAttribute('data-download'));
    // Load the neighbouring photos in the background so moving between them is quick.
    [i+1,i-1].forEach(function(k){new Image().src=links[(k+links.length)%links.length].getAttribute('href')});
  }
  links.forEach(function(a,n){
    a.addEventListener('click',function(e){
      e.preventDefault();opener=a;show(n);
      dlg.showModal();document.documentElement.style.overflow='hidden';
      dlg.querySelector('.lb-close').focus();
    });
  });
  dlg.addEventListener('close',function(){document.documentElement.style.overflow='';if(opener)opener.focus()});
  dlg.querySelector('.lb-close').addEventListener('click',function(){dlg.close()});
  dlg.querySelector('.lb-prev').addEventListener('click',function(){show(i-1)});
  dlg.querySelector('.lb-next').addEventListener('click',function(){show(i+1)});
  // Tapping the dark area around the photo closes the viewer.
  dlg.addEventListener('click',function(e){if(e.target===dlg||e.target.classList.contains('lb-stage'))dlg.close()});
  dlg.addEventListener('keydown',function(e){
    if(e.key==='ArrowLeft'){e.preventDefault();show(i-1)}
    else if(e.key==='ArrowRight'){e.preventDefault();show(i+1)}
  });
  // Swipe left or right on a phone or tablet.
  var x0=null,y0=0;
  dlg.addEventListener('touchstart',function(e){if(e.touches.length===1){x0=e.touches[0].clientX;y0=e.touches[0].clientY}},{passive:true});
  dlg.addEventListener('touchend',function(e){
    if(x0===null)return;
    var dx=e.changedTouches[0].clientX-x0,dy=e.changedTouches[0].clientY-y0;x0=null;
    if(Math.abs(dx)>50&&Math.abs(dx)>Math.abs(dy))show(dx<0?i+1:i-1);
  },{passive:true});
})();
