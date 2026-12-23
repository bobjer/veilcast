// Two private peers. SSH forwards only localhost signaling and the receiving test capture.
const {chromium}=require('playwright');
const fs=require('node:fs'),http=require('node:http'),path=require('node:path'),{spawn}=require('node:child_process');
const events=new Map(), pending=new Map(), stats={};
let browser,ssh,finished=false;
const port=18964, origin='http://127.0.0.1:'+port;
const host=process.argv[2], movie=process.argv[3];
const physical=process.argv[4]==='--physical';
let playback;
const server=http.createServer((req,res)=>{
 const k=req.url.slice(1);
 if(req.headers.host!=='127.0.0.1:'+port||req.headers.origin && req.headers.origin!==origin){res.writeHead(403).end();return}
 if(k===''){res.setHeader('Content-Type','text/html');return res.end(fs.readFileSync(path.join(__dirname,'peer.html')))}
 if(k==='physical')return res.end(JSON.stringify(physical));
 if(k==='video'){res.setHeader('Content-Type','video/webm');return res.end(fs.readFileSync(movie))}
 if(k==='favicon.ico')return res.writeHead(204).end();
 if(k==='done')return res.end(finished?'yes':'no');
 if(!/^(mac|receiver)-(sdp|stats|connected)$|^(raw|aec)(-go|-play|-end|\.pcm)$|^error$/.test(k))return res.writeHead(404).end();
 if(req.method==='GET'){
   if(events.has(k))res.end(events.get(k));
   else pending.set(k,res);
   return;
 }
 const blocks=[];let len=0;
 req.on('data',b=>{len+=b.length;if(len>8000000)req.destroy();else blocks.push(b)});
 req.on('end',()=>{
  const b=Buffer.concat(blocks);res.end('ok');
  if(physical && k.endsWith('-play')){
   playback=spawn('/usr/bin/afplay',['build/trial.wav']);
   playback.on('exit',code=>{console.log(k,'afplay exit',code);if(code!==0)finish(false)});
  }
  if(k==='error'){console.log(b.toString());return finish(false)}
  if(k.endsWith('.pcm')){fs.writeFileSync('build/'+k,b);console.log(k,b.length);return;}
  if(k.endsWith('-stats')||k.endsWith('-go')){stats[k]=JSON.parse(b);console.log(k,stats[k]);}
  else console.log(k);
  events.set(k,b);pending.get(k)?.end(b);
  if(events.has('mac-stats')&&events.has('receiver-stats')){
   fs.writeFileSync('build/call.json',JSON.stringify(stats,null,2));
   const ok=['mac','receiver'].every(p=>{let s=stats[p+'-stats'];return s.video.frames>20&&s.audio.packets>100&&s.rms>0})&&stats['raw-go'].aec===false&&stats['aec-go'].aec===true;
   finish(ok);
  }
 });
});
async function finish(ok){
 if(finished)return;
 if(playback?.exitCode===null)playback.kill();
 finished=true;process.exitCode=ok?0:1;
 await new Promise(r=>setTimeout(r,2500));await browser?.close();
 server.close();server.closeAllConnections();
 setTimeout(()=>{ssh?.kill();process.exit(process.exitCode)},2500).unref();
}
const timeout=setTimeout(()=>finish(false),115000);timeout.unref();
server.listen(port,'127.0.0.1',async()=>{
 try{
  if(physical && !process.env.VEILCAST_TEST_MICROPHONE) throw Error('Set VEILCAST_TEST_MICROPHONE');
  if(!host||!fs.existsSync(movie)||!fs.existsSync('build/trial.wav'))throw Error('Need receiver SSH host, WebM and build/trial.wav');
  const ps=fs.readFileSync(path.join(__dirname,'receiver.ps1'),'utf8');
  ssh=spawn('ssh',['-o','BatchMode=yes','-o','StrictHostKeyChecking=yes','-o','ExitOnForwardFailure=yes','-R','127.0.0.1:'+port+':127.0.0.1:'+port,host,'powershell.exe','-NoProfile','-NonInteractive','-EncodedCommand',Buffer.from(ps,'utf16le').toString('base64')],{stdio:'inherit'});
  ssh.on('exit',code=>{if(!finished){console.log('Receiver exited',code);finish(false)}});
  browser=await chromium.launch({executablePath:'/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',headless:true,args:[...(physical?[]:['--use-fake-device-for-media-stream','--use-file-for-fake-audio-capture='+path.resolve('build/trial.wav')]),'--autoplay-policy=no-user-gesture-required','--disable-background-timer-throttling','--disable-renderer-backgrounding']});
  const ctx=await browser.newContext();await ctx.grantPermissions(['microphone'],{origin});
  await ctx.addInitScript((label)=>{window.expectedPhysicalMicrophone=label}, process.env.VEILCAST_TEST_MICROPHONE || '');
  const page=await ctx.newPage();page.on('pageerror',console.error);await page.goto(origin+'/#mac');
 }catch(e){console.error(e);finish(false)}
});
