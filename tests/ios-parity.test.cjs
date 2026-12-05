const test=require('node:test');
const assert=require('node:assert/strict');
const crypto=require('node:crypto');
const fs=require('node:fs');
const path=require('node:path');
const root=path.resolve(__dirname,'..');
const {ENGINE,PRESET_LIBRARY}=require('../dist/testable.cjs');
const resources=path.join(root,'ios/Packages/HueBoardKit/Sources/HueBoardKit/Resources');
const contract=JSON.parse(fs.readFileSync(path.join(resources,'hue-board-contract.json'),'utf8'));
const golden=JSON.parse(fs.readFileSync(path.join(resources,'engine-golden.json'),'utf8'));
const read=p=>fs.readFileSync(path.join(root,p),'utf8');

test('bundled engine runtime matches src/engine.js and its manifest',()=>{
  const engine=fs.readFileSync(path.join(root,'src/engine.js'));
  const bridge=Buffer.from('globalThis.HueBoardEngineBridge={clean:function(settings){return ENGINE.clean(settings);},sample:function(time,position,settings,surge){const f=ENGINE.sample(time,position,ENGINE.clean(settings),surge||0);return {rgb:f.rgb,brightness:f.b};},xy:function(rgb,gamut){return ENGINE.xy(rgb,gamut||null);}};\n');
  const runtimePath=path.join(root,'ios/Packages/HueBoardKit/Sources/HueBoardAppleEngine/Resources/engine-runtime.js');
  const runtime=fs.readFileSync(runtimePath);
  const manifest=JSON.parse(fs.readFileSync(path.join(path.dirname(runtimePath),'engine-manifest.json'),'utf8'));
  assert.ok(runtime.subarray(0,engine.length).equals(engine));
  assert.ok(runtime.subarray(engine.length).equals(bridge));
  assert.equal(manifest.schema,1);
  assert.equal(manifest.release,require('../package.json').version);
  assert.equal(manifest.sha256,crypto.createHash('sha256').update(runtime).digest('hex'));
});

test('native contract mirrors JavaScript definitions',()=>{
  assert.equal(contract.schema,1);
  assert.equal(contract.release,require('../package.json').version);
  assert.equal(contract.patterns.length,ENGINE.shows.length);
  assert.equal(contract.palettes.length,ENGINE.palettes.length);
  assert.equal(contract.presets.length,PRESET_LIBRARY.length);
  assert.deepEqual(contract.patterns.map(x=>x.id),ENGINE.shows.map(x=>x[0]));
  assert.deepEqual(contract.presets.map(x=>x.id),PRESET_LIBRARY.map(x=>x.id));
  assert.equal(new Set(contract.presets.map(x=>x.id)).size,contract.presets.length);
});

test('native engine manifest covers all 512 deterministic frames',()=>{
  assert.equal(golden.schema,2);
  assert.equal(golden.release,require('../package.json').version);
  assert.equal(golden.algorithm,'sha256');
  assert.equal(golden.numberFormat,'fixed-11-posix');
  assert.equal(golden.caseCount,PRESET_LIBRARY.length*golden.times.length*golden.positions.length);
  const fixed=value=>Math.abs(value)<5e-12?'0.00000000000':Number(value).toFixed(11);
  const lines=[];
  const observed=[];
  for(const preset of PRESET_LIBRARY){
    const settings=ENGINE.clean({...ENGINE.defaults,...preset.settings,brightness:golden.brightness,seed:golden.seed,topology:golden.topology});
    for(const time of golden.times)for(const position of golden.positions){
      const frame=ENGINE.sample(time,position,settings,0);
      lines.push([preset.id,fixed(time),fixed(position),...frame.rgb.map(fixed),fixed(frame.b)].join('|')+'\n');
      if(golden.anchors.some(a=>a.preset===preset.id&&a.time===time&&a.position===position)){
        observed.push({preset:preset.id,time,position,rgb:frame.rgb.map(v=>+v.toFixed(12)),brightness:+frame.b.toFixed(12)});
      }
    }
  }
  assert.equal(lines.length,golden.caseCount);
  assert.equal(crypto.createHash('sha256').update(lines.join(''),'utf8').digest('hex'),golden.sha256);
  assert.deepEqual(observed,golden.anchors);
});

test('native app source preserves no-write-on-open and complete restore gates',()=>{
  const appModelFiles=fs.readdirSync(path.join(root,'ios/App'))
    .filter(name=>/^AppModel.*\.swift$/.test(name))
    .sort()
    .map(name=>read(path.join('ios/App',name)));
  const model=appModelFiles.join('\n');
  const connection=read('ios/App/AppModel+Connection.swift');
  const recovery=read('ios/App/AppModel+Recovery.swift');
  const everyday=read('ios/App/AppModel+Everyday.swift');
  const lightsView=read('ios/App/Views/LightsView.swift');
  const bridgeTransport=read('ios/Packages/HueBoardKit/Sources/HueBoardNativeCore/BridgeSceneTransport.swift');
  const journal=read('ios/Packages/HueBoardKit/Sources/HueBoardNativeCore/RestoreJournal+Capture.swift');
  const lookup=read('ios/Packages/HueBoardKit/Sources/HueBoardNativeCore/HueBridgeClient+SceneLookup.swift');
  const bootstrap=connection.slice(connection.indexOf('func bootstrap()'),connection.indexOf('func discoverBridges()'));
  assert.doesNotMatch(bootstrap,/updateLight\(|recallScene\(|createScene\(|updateScene\(/);
  const profileReady=bootstrap.indexOf('profile = savedProfile');
  const recoveryLoaded=bootstrap.indexOf('try await loadRecoveryState()');
  const verifyBridge=bootstrap.indexOf('client.verify(profile: savedProfile)');
  const loadKey=bootstrap.indexOf('keychain.credential(');
  assert.ok(profileReady>=0&&recoveryLoaded>profileReady&&verifyBridge>recoveryLoaded&&loadKey>verifyBridge,
    'Cold startup exposes saved recovery before Bridge or Keychain failures can disconnect it');
  assert.match(bridgeTransport,/scene\?\.group\?\.resourceID != area\.id/);
  assert.match(model,/Stop and restore the current area before switching/);
  assert.match(bridgeTransport,/ensureRestoreJournal/);
  assert.match(model,/markBridgeRequestPending/);
  assert.match(model,/markUncertain/);
  assert.match(model,/requiresRecovery/);
  assert.match(bridgeTransport,/recallAttempted/);
  assert.match(model,/No scene mutation or recall was sent/);
  assert.match(model,/func turnOffNow\(\)/);
  assert.match(model,/ContinuedLiveCoordinator\.shared\.cancel\(\)/);
  assert.match(model,/saved baseline is retained/);
  const capture=read('ios/Packages/HueBoardKit/Sources/HueBoardNativeCore/AppPersistence+RestoreCapture.swift');
  assert.match(recovery,/persistence\.captureRestoreBaseline/);
  assert.match(capture,/captureMissing\(from: area, touchedIDs: touchedIDs\)/);
  assert.match(journal,/let existing = capturedLightIDs/);
  assert.match(journal,/!existing\.contains\(\$0\.id\)/);
  const emergency=read('ios/Packages/HueBoardKit/Sources/HueBoardNativeCore/EmergencyOffOperation.swift');
  assert.match(everyday,/try await EmergencyOffOperation\.run\(/);
  assert.match(emergency,/targetIDs = journal\.capturedLightIDs/);
  assert.match(emergency,/No emergency-off command was accepted/);
  assert.match(emergency,/RestoreJournal\(bridgeID: profile\.bridgeID, area: fresh, lights: eligible\)\s+guard try await persistence\.replaceRestoreJournal\(journal, matching: nil\)/);
  const beforeStart=read('ios/App/AppModel+Live.swift').split('let previewDrain')[0];
  assert.match(beforeStart,/guard liveDuration\.isFinite, liveDuration > 0 else/);
  assert.match(lightsView, /RoomControls\(area: area, scope: scope\)\.id\(scope\)/);
  assert.match(lightsView, /@State private var roomBrightness: Double/);
  assert.match(lightsView, /State\(initialValue: area\.initialRoomBrightness\)/);
  assert.match(lightsView, /Slider\(value: \$roomBrightness, in: 1\.\.\.100, step: 1\)/);
  assert.doesNotMatch(lightsView, /onEditingChanged|model\.brightness\b/);
  assert.equal(lightsView.match(/model\.setAreaBrightness\(/g)?.length, 1);
  const applyAction = lightsView.match(/Button\("Apply brightness & turn on"\)\s*\{([^}]+)\}/)?.[1];
  assert.ok(applyAction, 'Room brightness has an explicit Apply action');
  assert.match(applyAction, /let target = roomBrightness[\s\S]*await model\.setAreaBrightness\(target, in: scope\)/);
  const brightnessCommand = everyday.match(/func setAreaBrightness\b[\s\S]*?^  \}/m)?.[0];
  assert.ok(brightnessCommand, 'The room brightness command exists');
  assert.doesNotMatch(brightnessCommand, /^\s*(?:self\.)?brightness\s*=(?!=)/m);
  assert.match(brightnessCommand, /area\.roomBrightnessActions\(for: value\)/);
  assert.match(lookup,/message\.contains\("HTTP 404"\)/);
  const captureIndex=bridgeTransport.indexOf('try await ensureRestoreJournal(');
  const updateIndex=bridgeTransport.indexOf('client.updateScene(');
  const createIndex=bridgeTransport.indexOf('client.createScene(');
  const recallIndex=bridgeTransport.indexOf('client.recallScene(');
  assert.ok(captureIndex>=0&&updateIndex>captureIndex&&createIndex>captureIndex&&recallIndex>captureIndex);
});

test('native app keeps credentials out of source and in Keychain',()=>{
  const roots=['ios/App','ios/Packages/HueBoardKit/Sources'];
  const files=[];
  const walk=dir=>fs.readdirSync(path.join(root,dir),{withFileTypes:true}).forEach(e=>{
    const rel=path.join(dir,e.name);e.isDirectory()?walk(rel):/\.(swift|plist|yml)$/.test(e.name)&&files.push(rel);
  });
  roots.forEach(walk);
  const source=files.map(read).join('\n');
  assert.doesNotMatch(source,/hue-application-key\s*[:=]\s*["'][A-Za-z0-9_-]{16,}/i);
  assert.doesNotMatch(source,/(?:manualHost|host)\s*=\s*["'](?:10|192\.168|172\.(?:1[6-9]|2\d|3[01]))\.\d+\.\d+["']/);
  assert.match(read('ios/App/Services/KeychainVault.swift'),/kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly/);
  const bridgeClient=read('ios/Packages/HueBoardKit/Sources/HueBoardNativeCore/HueBridgeClient.swift');
  assert.match(bridgeClient,/HuePairingRequest\(devicetype: "hue_board#iphone"\)/);
  assert.doesNotMatch(bridgeClient,/generateclientkey: false\)/);
  assert.doesNotMatch(bridgeClient,/let generateclientkey: Bool/);
  assert.doesNotMatch(bridgeClient,/prefix\(160\)/);
  assert.match(bridgeClient,/resourceType == "scene"/);
  assert.doesNotMatch(bridgeClient,/response\.data\.first\?\.resourceID/);
  assert.match(read('ios/App/AppModel+Events.swift'),/markBridgeReported\(\)/);
});

test('native local transport verifies bridge identity and pins its certificate',()=>{
  const tls=read('ios/Packages/HueBoardKit/Sources/HueBoardNativeCore/HueBridgeTLS.swift');
  const client=read('ios/Packages/HueBoardKit/Sources/HueBoardNativeCore/HueBridgeClient.swift');
  const models=read('ios/Packages/HueBoardKit/Sources/HueBoardNativeCore/Models.swift');
  const connection=read('ios/App/AppModel+Connection.swift');
  const sheet=read('ios/App/Views/ConnectionSheet.swift');
  const plist=read('ios/App/Info.plist');
  // Hue certificates can bind the Bridge ID by Common Name without a DNS SAN.
  // Require explicit ID/pin validation plus hostname-independent SSL policy.
  assert.match(tls,/SecCertificateCopyCommonName\(leaf,/);
  assert.match(tls,/expectedBridgeID: expectedBridgeID,/);
  assert.match(tls,/pinnedSHA256: pinnedSHA256/);
  assert.match(tls,/SecPolicyCreateSSL\(true, nil\)/);
  assert.match(tls,/SecTrustEvaluateWithError\(trust,/);
  assert.match(tls,/SecTrustSetAnchorCertificates\(/);
  assert.match(tls,/pinnedSHA256/);
  assert.match(tls,/certificate changed/i);
  assert.match(client,/func verify\(profile:/);
  assert.match(client,/requirePinned\(profile\)/);
  assert.match(client,/bridgeID == response\.certificate\.bridgeID/);
  assert.match(models,/certificateSHA256/);
  assert.match(connection,/client\.verify\(profile: savedProfile\)/);
  assert.match(sheet, /pending\.displayCertificateSHA256/);
  assert.match(sheet, /profile\.displayCertificateSHA256/);
  assert.match(sheet, /changed certificate blocks reconnection/i);
  assert.doesNotMatch(plist,/NSAllowsArbitraryLoads|NSExceptionAllowsInsecureHTTPLoads/);
});

test('native discovery and readback streams are bounded and non-writing',()=>{
  const discovery=read('ios/App/Services/HueLocalDiscovery.swift');
  const connection=read('ios/App/AppModel+Connection.swift');
  const stream=read('ios/Packages/HueBoardKit/Sources/HueBoardNativeCore/HueEventStreamClient.swift');
  const events=read('ios/Packages/HueBoardKit/Sources/HueBoardKit/HueEvents.swift');
  const plist=read('ios/App/Info.plist');
  assert.match(discovery,/NWBrowser/);
  assert.match(discovery,/bonjourWithTXTRecord\(type: "_hue\._tcp", domain: "local\."\)/);
  assert.match(discovery,/record\["bridgeid"\]/);
  assert.match(discovery,/currentPath\?\.remoteEndpoint/);
  assert.match(discovery,/keepAlive = self/);
  assert.match(discovery,/options\.version = \.v4/);
  assert.match(connection,/localDiscovery\.discover\(\)/);
  assert.match(connection,/client\.discover\(\)/);
  assert.match(plist,/NSBonjourServices/);
  assert.match(plist,/_hue\._tcp/);
  assert.doesNotMatch(discovery,/updateLight\(|recallScene\(|createScene\(|updateScene\(/);
  assert.match(stream,/case 429:/);
  assert.match(stream,/case 500\.\.<600:/);
  assert.match(stream,/text\/event-stream/);
  assert.match(events,/maximumEventBytes = 256 \* 1_024/);
  assert.doesNotMatch(stream,/updateLight\(|recallScene\(|createScene\(|updateScene\(/);
});

test('native project includes exact engine and explicit continued-processing contract',()=>{
  const project=read('ios/project.yml');
  const coordinator=read('ios/App/Services/ContinuedLiveCoordinator.swift');
  const plist=read('ios/App/Info.plist');
  assert.match(project,/product: HueBoardAppleEngine/);
  assert.match(coordinator,/@available\(iOS 26\.0/);
  assert.match(coordinator,/BGContinuedProcessingTaskRequest/);
  assert.match(coordinator,/request\.strategy = \.fail/);
  assert.match(plist,/\$\(PRODUCT_BUNDLE_IDENTIFIER\)\.live\.\*/);
  assert.match(plist,/NSLocalNetworkUsageDescription/);
  const runner=read('ios/Packages/HueBoardKit/Sources/HueBoardNativeCore/NativeLiveRunner.swift');
  assert.match(runner,/minimumCycleSeconds/);
  assert.match(runner,/Task\.sleep\(\s*for:/);
  const transports=read('ios/Packages/HueBoardKit/Sources/HueBoardNativeCore/HueLightFrameTransports.swift');
  assert.match(runner,/LightingFrame\(sequence:/);
  assert.match(runner,/submit: @escaping @Sendable/);
  assert.match(transports,/actor RestAmbientTransport/);
  assert.match(transports,/supportsHighRateFrames: false/);
});
