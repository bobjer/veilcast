// Run on the same Mac as both peers. No public signaling, ICE servers, screen grabs or saved media.
const { chromium } = require('playwright');
const { spawn } = require('node:child_process');
const { once } = require('node:events');
const { setTimeout: pause } = require('node:timers/promises');
const { resolve } = require('node:path');
const mode = process.argv[2];
if (!['--self-test', '--processed-usb', '--native', '--browser-usb', '--obs'].includes(mode))
  throw Error('Specify an explicit call mode');
if (mode === '--processed-usb' && !process.env.VEILCAST_TEST_MICROPHONE)
  throw Error('Set VEILCAST_TEST_MICROPHONE to the exact physical microphone name');
const origin = 'http://127.0.0.1:18894';
let browser,
  capture,
  totalFrames = 0,
  audioBlocks = 0,
  captureError;
const workers = [];
const deadline = setTimeout(() => {
  console.error('call timeout');
  workers.forEach((p) => p.kill());
  capture?.kill();
  browser?.close().finally(() => process.exit(1));
}, 60000);
function worker(kind) {
  const p = spawn(resolve(__dirname, '../../build/device-install/USBCall'), ['--' + kind], {
    stdio: ['pipe', 'pipe', 'inherit'],
  });
  workers.push(p);
  let buffer = Buffer.alloc(0);
  const pending = [];
  const failed = () => {
    captureError = kind + ' worker stopped';
    while (pending.length) pending.shift()(null);
  };
  p.on('error', failed);
  p.stdin.on('error', failed);
  p.on('exit', failed);
  p.stdout.on('data', (chunk) => {
    buffer = Buffer.concat([buffer, chunk]);
    while (buffer.length >= 4) {
      const size = buffer.readUInt32LE();
      if (size > 8_000_000) {
        p.kill();
        return;
      }
      if (buffer.length < 4 + size) break;
      const payload = buffer.subarray(4, 4 + size);
      buffer = buffer.subarray(4 + size);
      if (kind === 'video') totalFrames++;
      else audioBlocks++;
      pending.shift()(payload.toString('base64'));
    }
  });
  return (time, encoded) =>
    new Promise((ok) => {
      if (captureError || pending.length > 6) {
        ok(null);
        return;
      }
      const media = Buffer.from(encoded, 'base64');
      const head = Buffer.alloc(12);
      head.writeUInt32LE(media.length);
      head.writeDoubleLE(time, 4);
      pending.push(ok);
      p.stdin.write(Buffer.concat([head, media]));
    });
}
async function peerSetup(expectedPhysicalMicrophone) {
  const pc = (window.pc = new RTCPeerConnection({ iceServers: [] }));
  window.media = async function (source) {
    const a = (window.ac = new AudioContext({ sampleRate: 48000 }));
    await a.resume();
    const stream = new MediaStream();
    let names = [];
    if (source !== '--self-test') {
      const devices = await navigator.mediaDevices.enumerateDevices();
      const exact = (kind, label) => {
        const matching = devices.filter(
          (d) =>
            d.kind === kind &&
            d.label.replace(/ \((?:[\da-f]{4}:[\da-f]{4}|Virtual|Built-in)\)$/i, '') === label,
        );
        if (matching.length !== 1 || !matching[0].deviceId)
          throw Error('Expected one ' + kind + ', found ' + matching.length);
        return { deviceId: { exact: matching[0].deviceId } };
      };
      if (source === '--processed-usb') {
        const physical = (window.physical = await navigator.mediaDevices.getUserMedia({
          video: {
            ...exact('videoinput', 'USB CAMERA'),
            width: { ideal: 1280 },
            height: { ideal: 720 },
            frameRate: { ideal: 30 },
          },
          audio: {
            ...exact('audioinput', expectedPhysicalMicrophone),
            echoCancellation: false,
            noiseSuppression: false,
            autoGainControl: false,
          },
        }));
        names.push('physical camera and microphone through VeilCast');
        const original = document.createElement('video');
        original.srcObject = physical;
        original.muted = true;
        original.playsInline = true;
        await original.play();
        const src = document.createElement('canvas'),
          dest = document.createElement('canvas');
        dest.width = src.width = original.videoWidth;
        dest.height = src.height = original.videoHeight;
        const grab = src.getContext('2d', { alpha: false }),
          output = dest.getContext('2d', { alpha: false });
        const encode = async () => {
          grab.drawImage(original, 0, 0);
          const jpeg = await window.processVideo(
            a.currentTime,
            src.toDataURL('image/jpeg', 0.93).split(',')[1],
          );
          if (!jpeg) return;
          const bitmap = await createImageBitmap(
            new Blob([Uint8Array.from(atob(jpeg), (c) => c.charCodeAt(0))], { type: 'image/jpeg' }),
          );
          output.drawImage(bitmap, 0, 0);
          bitmap.close();
          original.requestVideoFrameCallback(encode);
        };
        const pcm = (window.pcm = a.createScriptProcessor(2048, 1, 1));
        const live = (window.live = a.createMediaStreamSource(physical));
        live.connect(pcm);
        pcm.connect(a.destination);
        pcm.onaudioprocess = (e) => {
          const samples = e.inputBuffer.getChannelData(0);
          const bytes = new Uint8Array(samples.buffer, samples.byteOffset, samples.byteLength);
          window.processAudio(e.playbackTime, btoa(String.fromCharCode(...bytes)));
          e.outputBuffer.getChannelData(0).fill(0);
        };
        await encode();
        const processedVideo = dest.captureStream(30).getVideoTracks()[0];
        processedVideo.contentHint = 'detail';
        stream.addTrack(processedVideo);
      }
      const mic = exact('audioinput', 'VeilCast Microphone');
      const cam =
        source === '--native'
          ? exact('videoinput', 'VeilCast Camera')
          : source === '--browser-usb'
            ? exact('videoinput', 'USB CAMERA')
            : source === '--obs'
              ? {
                  ...exact('videoinput', 'OBS Virtual Camera'),
                  width: { ideal: 1280 },
                  height: { ideal: 720 },
                }
              : false;
      const real = await navigator.mediaDevices.getUserMedia({
        audio: { ...mic, echoCancellation: false, noiseSuppression: false, autoGainControl: false },
        video: cam,
      });
      for (const track of real.getTracks()) {
        if (source === '--obs' && track.kind === 'video') track.contentHint = 'detail';
        stream.addTrack(track);
        names.push(track.kind + ' input');
      }
    }
    if (source === '--self-test') {
      const canvas = (window.canvas = document.createElement('canvas'));
      canvas.width = 320;
      canvas.height = 180;
      const ctx = canvas.getContext('2d', { alpha: false });
      let n = 0;
      window.timer = setInterval(() => {
        ctx.fillStyle = 'rgb(15,93,135)';
        ctx.fillRect(0, 0, 320, 180);
        ctx.fillStyle = 'white';
        ctx.fillRect((n++ * 4) % 280, 24, 40, 64);
      }, 40);
      const osc = (window.tone = a.createOscillator());
      const gain = a.createGain();
      gain.gain.value = 0.05;
      const sink = (window.out = a.createMediaStreamDestination());
      osc.connect(gain).connect(sink);
      osc.start();
      stream.addTrack(sink.stream.getAudioTracks()[0]);
      names = ['generated return video', 'generated tone'];
      stream.addTrack(canvas.captureStream(30).getVideoTracks()[0]);
    }
    window.local = stream;
    for (const track of stream.getTracks()) pc.addTrack(track, stream);
    return names;
  };
  const video = (window.preview = document.createElement('video'));
  video.muted = true;
  video.playsInline = true;
  video.autoplay = true;
  document.body.appendChild(video);
  pc.ontrack = ({ streams, track }) => {
    const remote = streams[0];
    if (track.kind === 'video') {
      video.srcObject = remote;
      video.play().catch(() => {});
    }
    if (track.kind === 'audio') {
      const ac = window.ac;
      const incoming = ac.createMediaStreamSource(new MediaStream([track]));
      const analyser = ac.createAnalyser(),
        mute = ac.createGain();
      mute.gain.value = 0;
      incoming.connect(analyser).connect(mute).connect(ac.destination);
      window.incoming = incoming;
      window.peak = 0;
      const values = new Float32Array(1024);
      window.meter = setInterval(() => {
        analyser.getFloatTimeDomainData(values);
        for (const v of values) window.peak = Math.max(window.peak, Math.abs(v));
      }, 25);
    }
  };
  window.negotiate = async (offer) => {
    if (offer) await pc.setRemoteDescription(offer);
    await pc.setLocalDescription(offer ? await pc.createAnswer() : await pc.createOffer());
    if (pc.iceGatheringState !== 'complete')
      await new Promise((ok, fail) => {
        const stop = setTimeout(() => fail(Error('local ICE timeout')), 7500);
        pc.onicegatheringstatechange = () => {
          if (pc.iceGatheringState === 'complete') {
            clearTimeout(stop);
            ok();
          }
        };
      });
    return pc.localDescription.toJSON();
  };
  window.summary = async () => {
    const stats = await pc.getStats(),
      v = {};
    for (const s of stats.values())
      if (s.type === 'inbound-rtp') {
        if (s.kind === 'video')
          Object.assign(v, {
            frames: s.framesDecoded,
            width: s.frameWidth,
            height: s.frameHeight,
            videoBytes: s.bytesReceived,
            dropped: s.framesDropped,
          });
        if (s.kind === 'audio')
          Object.assign(v, {
            samples: s.totalSamplesReceived,
            energy: s.totalAudioEnergy,
            audioBytes: s.bytesReceived,
          });
      }
    const canvas = document.createElement('canvas');
    canvas.width = 80;
    canvas.height = 45;
    const ctx = canvas.getContext('2d');
    ctx.drawImage(video, 0, 0, 80, 45);
    const rgba = ctx.getImageData(0, 0, 80, 45).data;
    let low = 255,
      high = 0;
    for (let i = 0; i < rgba.length; i += 4) {
      const light = (rgba[i] + rgba[i + 1] + rgba[i + 2]) / 3;
      low = Math.min(low, light);
      high = Math.max(high, light);
    }
    let changed = 0;
    if (window.previousPixels)
      for (let i = 0; i < rgba.length; i += 4)
        if (
          rgba[i] !== window.previousPixels[i] ||
          rgba[i + 1] !== window.previousPixels[i + 1] ||
          rgba[i + 2] !== window.previousPixels[i + 2]
        )
          changed++;
    window.previousPixels = new Uint8ClampedArray(rgba);
    const peak = window.peak;
    window.peak = 0;
    return {
      ...v,
      changedPixels: changed,
      connected: pc.connectionState === 'connected',
      range: Math.round(high - low),
      peak,
    };
  };
}
async function run() {
  browser = await chromium.launch({
    executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    headless: true,
    args: [
      '--autoplay-policy=no-user-gesture-required',
      '--disable-background-timer-throttling',
      '--disable-renderer-backgrounding',
    ],
  });
  const pages = [];
  for (let i = 0; i < 2; i++) {
    const context = await browser.newContext({ serviceWorkers: 'block' });
    if (i === 0 && mode !== '--self-test')
      await context.grantPermissions(['camera', 'microphone'], { origin });
    // Playwright fulfills both pages entirely in memory. There is no listening HTTP socket.
    await context.route('**/*', (r) => {
      const url = r.request().url();
      if (url === origin + '/')
        return r.fulfill({ contentType: 'text/html', body: '<!doctype html><body></body>' });

      return r.abort();
    });
    const p = await context.newPage();
    await p.goto(origin + '/');
    await p.evaluate(peerSetup, process.env.VEILCAST_TEST_MICROPHONE || '');
    pages.push(p);
  }
  const [sender, receiver] = pages;
  if (mode === '--processed-usb') {
    await sender.exposeFunction('processVideo', worker('video'));
    await sender.exposeFunction('processAudio', worker('audio'));
  }
  const names = await sender.evaluate((m) => window.media(m), mode);
  await receiver.evaluate(() => window.media('--self-test'));
  if (mode === '--browser-usb') {
    capture = spawn(
      resolve(__dirname, '../../build/device-install/OutputCheck'),
      ['--veilcast-audio-only'],
      { stdio: ['pipe', 'inherit', 'inherit'] },
    );
    capture.on('error', (err) => {
      captureError = err.message;
    });
    capture.on('exit', (code) => {
      captureError = 'HAL output producer ended ' + code;
    });
  }
  const videoInput = await sender.evaluate(() => {
    const { width, height, frameRate } = window.local.getVideoTracks()[0].getSettings();
    return { width, height, frameRate };
  });
  const offer = await sender.evaluate(() => window.negotiate());
  const answer = await receiver.evaluate((o) => window.negotiate(o), offer);
  await sender.evaluate((a) => window.pc.setRemoteDescription(a), answer);
  if (mode === '--obs') {
    await sender.evaluate(async () => {
      const video = window.pc.getSenders().find((sender) => sender.track?.kind === 'video');
      const parameters = video.getParameters();
      parameters.degradationPreference = 'maintain-resolution';
      await video.setParameters(parameters);
    });
  }
  await Promise.all(
    pages.map((p) =>
      p.waitForFunction(
        () => window.pc.connectionState === 'connected' && window.preview.readyState >= 2,
        null,
        { timeout: 11000 },
      ),
    ),
  );
  const first = totalFrames,
    firstAudio = audioBlocks;
  // Inbound RTP counters cover the connection including initial setup.
  // Measure decoder progress and peak audio within the same timed window.
  const before = await Promise.all(
    [receiver, sender].map((p) => p.evaluate(() => window.summary())),
  );
  const ms = mode === '--self-test' ? 3000 : 10000;
  await pause(ms);
  const [outbound, back] = await Promise.all(
    [receiver, sender].map((p) => p.evaluate(() => window.summary())),
  );
  console.log(
    JSON.stringify({
      mode,
      names,
      videoInput,
      windowSeconds: ms / 1000,
      decodedInWindow: outbound.frames - before[0].frames,
      samplesInWindow: outbound.samples - before[0].samples,
      bridgeFrames: mode === '--processed-usb' ? totalFrames - first : undefined,
      audioBlocks: mode === '--processed-usb' ? audioBlocks - firstAudio : undefined,
      outbound,
      back,
    }),
  );
  if (
    captureError ||
    (mode === '--processed-usb' && (totalFrames - first < 10 || audioBlocks - firstAudio < 50))
  )
    throw Error(captureError || 'USB frames stalled');
  for (const [i, m] of [outbound, back].entries())
    if (
      !m.connected ||
      !(
        m.frames - before[i].frames >= 12 &&
        m.changedPixels > 0 &&
        m.range > 3 &&
        m.samples - before[i].samples > 4096 &&
        (m.energy > before[i].energy || m.peak > 0)
      )
    )
      throw Error('Receiver did not confirm decoded frames and non-silent audio');
}
run()
  .catch((e) => {
    console.error('Call failed:', e.message.split('\n')[0].slice(0, 300));
    process.exitCode = 1;
  })
  .finally(async () => {
    if (capture && capture.exitCode === null && !capture.signalCode) {
      const ended = once(capture, 'exit');

      capture.stdin.end('stop');
      await Promise.race([ended, pause(1500)]);
      if (capture.exitCode === null) capture.kill();
    }
    await browser?.close();
    await Promise.all(
      workers.map(async (p) => {
        if (p.exitCode !== null || p.signalCode) return;
        const ended = once(p, 'exit');
        p.stdin.end();
        await Promise.race([ended, pause(1800)]);
        if (p.exitCode === null) p.kill();
      }),
    );
    clearTimeout(deadline);
  });
