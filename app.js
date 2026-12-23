'use strict';
const el=id=>document.getElementById(id);
const reduced=matchMedia('(prefers-reduced-motion: reduce)');
const groups={eyes:'eyeanswer',ears:'earanswer'};
function reset(group,message){
  el(groups[group]).textContent=message;
  for(const btn of el(group).children){btn.className='';btn.disabled=false}
}
function choice(group,correct,explain){
  [...el(group).children].forEach((btn,i)=>{
    btn.onclick=()=>{
      [...el(group).children].forEach((b,k)=>{
        b.disabled=true;
        if(k===correct()) b.className='correct';
        else if(k===i)b.className='wrong';
      });
      el(groups[group]).textContent=(i===correct()?'You got it. ':'Close. ')+explain();
    }
  })
}
let clip='johnny', playing=!reduced.matches;
function show(){
  el('gaze').src='media/'+clip+(playing?'.gif':'.jpg');
  el('motion').textContent=playing?'Ⅱ Pause':'▶ Play';
  el('motion').setAttribute('aria-label',playing?'Pause gaze animation':'Play gaze animation');
}
show();
el('motion').onclick=()=>{playing=!playing;show()};
el('switch').onclick=()=>{
  clip=clip==='johnny'?'akiyo':'johnny';show();
  reset('eyes','New clip. Look for small steps followed by a quick return.');
};
choice('eyes',()=>clip==='johnny'?1:0,()=> (clip==='johnny'?'B':'A')+' uses Reading mode. The other side uses Video Call. Both start with the same footage.');
const listen=[...document.querySelectorAll('.listen')];
let decoy=Math.random()<0.5?0:1;
let active, timer;
function stop(){clearTimeout(timer);if(active){active.pause();active.currentTime=0} listen.forEach(b=>b.classList.remove('active'))}
function sounds(){
  stop();
  listen.forEach((btn,i)=>{
    const file='media/click-'+(i===decoy?5:1)+'.wav';
    const audio=new Audio(file);
    btn.onclick=async()=>{
      stop();active=audio;btn.classList.add('active');
      try{await audio.play()}catch{el('earanswer').textContent='Could not play the clip. Check your audio settings.'}
      timer=setTimeout(()=>btn.classList.remove('active'),550)
    };
    const canvas=btn.querySelector('canvas'), ctx=canvas.getContext('2d');
    const peaks=waves[i===decoy?1:0];
    ctx.clearRect(0,0,660,130);
    ctx.fillStyle='#59f4d0';
    peaks.forEach((v,j)=>ctx.fillRect(j*6,65-v,3.5,2*v))
  })
}
const waves=[[2, 2, 2, 2, 2, 2, 10, 11, 11, 8, 10, 10, 9, 8, 10, 9, 10, 11, 11, 13, 12, 14, 16, 16, 14, 49, 55, 41, 40, 58, 61, 41, 29, 29, 26, 53, 46, 39, 34, 21, 21, 20, 25, 39, 36, 29, 24, 52, 48, 34, 28, 26, 33, 22, 23, 20, 23, 24, 23, 22, 26, 22, 22, 14, 14, 15, 20, 18, 18, 19, 15, 18, 20, 15, 10, 13, 16, 19, 13, 13, 15, 17, 14, 13, 11, 14, 11, 13, 14, 17, 14, 13, 13, 12, 10, 10, 11, 14, 12, 14, 13, 18, 2, 2, 2, 2, 2, 2, 2, 2], [2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 24, 24, 31, 31, 29, 32, 51, 50, 61, 61, 39, 52, 55, 35, 41, 46, 38, 41, 25, 31, 35, 33, 25, 26, 25, 27, 30, 28, 32, 26, 21, 30, 34, 24, 24, 23, 27, 24, 27, 21, 19, 19, 19, 26, 23, 25, 22, 25, 24, 21, 30, 50, 43, 32, 34, 37, 27, 22, 18, 12, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2]];
sounds();
el('shuffle').onclick=()=>{
  decoy=Math.random()<0.5?0:1;sounds();
  reset('ears','Listen again. The order is randomized each time.');
};
choice('ears',()=>decoy,()=> (decoy?'B':'A')+' is the replay. Astra mistook it for a real click and labeled the real click a decoy.');
el('share').onclick=async()=>{
  const url=document.querySelector('link[rel=canonical]').href+'#tests';
  try{
    if(navigator.share){await navigator.share({title:'VeilCast',text:'Can you spot the keyboard click that fooled AI?',url})}
    else{await navigator.clipboard.writeText(url);el('shared').textContent='Challenge link copied.'}
  }catch(err){if(err.name!=='AbortError')el('shared').textContent=url}
};
