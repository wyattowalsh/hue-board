'use strict';

// These black-box checks simulate Apple command outputs. They exercise the real
// shell entry points without signing, installing, or accessing a physical device.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const root = path.resolve(__dirname, '..');
const bundleID = 'com.example.HueBoard.test';
const teamID = 'TESTTEAM01';
const deviceID = '00000000-1111111111111111';
const project = fs.readFileSync(path.join(root, 'ios/project.yml'), 'utf8');
const version = project.match(/^\s+MARKETING_VERSION:\s*(\S+)/m)[1];
const build = project.match(/^\s+CURRENT_PROJECT_VERSION:\s*(\S+)/m)[1];

function fixture(t) {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'hue-device-test-'));
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  const ios = path.join(directory, 'ios');
  const scripts = path.join(ios, 'scripts');
  const bin = path.join(directory, 'bin');
  const derived = path.join(directory, 'Derived Data');
  const app = path.join(derived, 'Build/Products/Debug-iphoneos/Hue Board.app');
  const callsFile = path.join(directory, 'calls.jsonl');
  fs.mkdirSync(scripts, { recursive: true });
  fs.mkdirSync(bin);
  fs.mkdirSync(app, { recursive: true });
  for (const name of ['device-run.sh', 'device-doctor.sh']) {
    fs.copyFileSync(path.join(root, 'ios/scripts', name), path.join(scripts, name));
  }
  fs.writeFileSync(path.join(ios, 'project.yml'), project);
  const metadata = {
    CFBundleIdentifier: bundleID,
    CFBundleShortVersionString: version,
    CFBundleVersion: build,
    DTPlatformName: 'iphoneos',
  };
  const writeMetadata = () => fs.writeFileSync(path.join(app, 'Info.plist'), JSON.stringify(metadata));
  writeMetadata();

  const shim = `#!${process.execPath}
const fs = require('node:fs');
const path = require('node:path');
const command = path.basename(process.argv[1]);
const args = process.argv.slice(2);
fs.appendFileSync(process.env.HUE_TEST_CALLS, JSON.stringify({ command, args }) + '\\n');
switch (command) {
  case 'uname': console.log('Darwin'); break;
  case 'xcodebuild':
    if (args[0] !== '-version') process.exit(40);
    console.log('Xcode 27.2\\nBuild version TEST'); break;
  case 'xcode-select': console.log('/Applications/TestXcode.app/Contents/Developer'); break;
  case 'security': console.log('1) TEST Apple Development: Test Account (TESTTEAM01)'); break;
  case 'git':
    if (args.includes('rev-parse')) console.log('0123456789012345678901234567890123456789');
    break;
  case 'corepack': case 'swift':
    console.error('Unexpected source preparation in install/configuration test'); process.exit(41);
    break;
  case 'plutil': {
    const value = JSON.parse(fs.readFileSync(args.at(-1), 'utf8'))[args[1]];
    if (value === undefined) process.exit(1);
    console.log(value); break;
  }
  case 'codesign':
    if (args[0] === '--verify') process.exit(Number(process.env.HUE_TEST_VERIFY_RESULT || 0));
    if (Number(process.env.HUE_TEST_DISPLAY_RESULT || 0)) process.exit(1);
    console.error('Identifier=' + process.env.HUE_TEST_SIGNED_IDENTIFIER);
    console.error('TeamIdentifier=' + process.env.HUE_TEST_SIGNED_TEAM);
    break;
  case 'xcrun':
    if (args[0] === '--sdk') console.log('27.2');
    else if (args.slice(0, 4).join(' ') === 'devicectl device info details') {
      console.log('PRIVATE_DEVICE_DETAILS: CoreDevice ID differs from provisioning UDID');
      process.exit(Number(process.env.HUE_TEST_DETAILS_RESULT || 0));
    } else if (args.slice(0, 4).join(' ') !== 'devicectl device install app') process.exit(42);
    break;
  default: process.exit(43);
}
`;
  for (const name of ['uname', 'xcodebuild', 'xcrun', 'xcode-select', 'security', 'git', 'corepack', 'swift', 'codesign', 'plutil']) {
    fs.writeFileSync(path.join(bin, name), shim, { mode: 0o755 });
  }
  const environment = {
    ...process.env,
    PATH: `${bin}${path.delimiter}${process.env.PATH}`,
    HUE_BOARD_DERIVED_DATA: derived,
    HUE_BOARD_TEAM_ID: teamID,
    HUE_BOARD_DEVICE_ID: deviceID,
    HUE_BOARD_BUNDLE_ID: bundleID,
    HUE_BOARD_XCODE_PATH: '',
    HUE_TEST_CALLS: callsFile,
    HUE_TEST_SIGNED_IDENTIFIER: bundleID,
    HUE_TEST_SIGNED_TEAM: teamID,
    HUE_TEST_VERIFY_RESULT: '0',
    HUE_TEST_DISPLAY_RESULT: '0',
    HUE_TEST_DETAILS_RESULT: '0',
  };
  return {
    directory, ios, derived, app, metadata, writeMetadata, environment,
    run(command = 'device-install', override = {}) {
      return spawnSync('bash', [path.join(scripts, 'device-run.sh'), command], {
        encoding: 'utf8', env: { ...environment, ...override },
      });
    },
    doctor(override = {}) {
      return spawnSync('bash', [path.join(scripts, 'device-doctor.sh')], {
        encoding: 'utf8', env: { ...environment, ...override },
      });
    },
    calls() {
      return fs.existsSync(callsFile)
        ? fs.readFileSync(callsFile, 'utf8').trim().split('\n').filter(Boolean).map(JSON.parse)
        : [];
    },
  };
}

function installs(f) {
  return f.calls().filter(call => call.command === 'xcrun'
    && call.args.slice(0, 4).join(' ') === 'devicectl device install app');
}

test('device install selects the exact app and verifies its identity before invoking devicectl', t => {
  const f = fixture(t);
  fs.mkdirSync(path.join(f.derived, 'Build/Products/Debug-iphoneos/AAAA-Unrelated.app'));
  const result = f.run();
  assert.equal(result.status, 0, result.stderr || result.stdout);
  assert.deepEqual(installs(f), [{
    command: 'xcrun',
    args: ['devicectl', 'device', 'install', 'app', '--device', deviceID, f.app],
  }]);
  const calls = f.calls();
  const verify = calls.findIndex(call => call.command === 'codesign' && call.args[0] === '--verify');
  const install = calls.findIndex(call => call.command === 'xcrun' && call.args.includes('install'));
  assert.deepEqual(calls[verify].args, ['--verify', '--deep', '--strict', f.app]);
  assert.ok(verify >= 0 && verify < install);
  assert.ok(calls.some(call => call.command === 'codesign' && call.args[0] === '-dv'));
  assert.ok(!calls.some(call => call.command === 'corepack' || call.command === 'swift'));
});

test('device install rejects an unrelated app when the expected product is missing', t => {
  const f = fixture(t);
  fs.renameSync(f.app, path.join(path.dirname(f.app), 'Other.app'));
  const result = f.run();
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /No built Hue Board iPhone app/);
  assert.equal(installs(f).length, 0);
});

for (const [key, value, message] of [
  ['CFBundleIdentifier', 'com.example.Other', /bundle identifier does not match/],
  ['CFBundleShortVersionString', '0.0.0', /version does not match/],
  ['CFBundleVersion', '0', /build number does not match/],
  ['DTPlatformName', 'iphonesimulator', /not an iPhoneOS product/],
  ['CFBundleIdentifier', undefined, /no readable CFBundleIdentifier/],
]) {
  test(`device install rejects invalid ${key} (${value ?? 'missing'}) without installing`, t => {
    const f = fixture(t);
    f.metadata[key] = value;
    f.writeMetadata();
    const result = f.run();
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, message);
    assert.equal(installs(f).length, 0);
  });
}

for (const [name, override, message] of [
  ['signature', { HUE_TEST_VERIFY_RESULT: '1' }, /signature verification failed/],
  ['signature metadata', { HUE_TEST_DISPLAY_RESULT: '1' }, /Could not read.*signing identity/],
  ['signed identifier', { HUE_TEST_SIGNED_IDENTIFIER: 'com.example.Other' }, /Signed app identifier does not match/],
  ['team', { HUE_TEST_SIGNED_TEAM: 'OTHERTEAM1' }, /Signed app team does not match/],
]) {
  test(`device install rejects mismatched ${name} without installing`, t => {
    const f = fixture(t);
    const result = f.run('device-install', override);
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, message);
    assert.equal(installs(f).length, 0);
  });
}

for (const key of ['HUE_BOARD_TEAM_ID', 'HUE_BOARD_DEVICE_ID']) {
  test(`device build rejects missing ${key} before source preparation`, t => {
    const f = fixture(t);
    const result = f.run('device-build', { [key]: '' });
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, new RegExp(key));
    assert.deepEqual(f.calls(), [], 'Missing configuration must fail before invoking toolchain or dependency commands');
  });
}

test('doctor resolves the selected device directly and honors the device.env report location', t => {
  const f = fixture(t);
  const location = path.join(f.directory, 'Local Derived Data');
  fs.writeFileSync(path.join(f.ios, 'device.env'), `HUE_BOARD_DERIVED_DATA='${location}'\n`);
  const result = f.doctor();
  assert.equal(result.status, 0, result.stderr || result.stdout);
  const detailCalls = f.calls().filter(call => call.command === 'xcrun' && call.args[0] === 'devicectl');
  assert.deepEqual(detailCalls, [{
    command: 'xcrun', args: ['devicectl', 'device', 'info', 'details', '--device', deviceID],
  }]);
  assert.ok(!fs.existsSync(path.join(f.derived, 'preflight.txt')));
  const report = fs.readFileSync(path.join(location, 'preflight.txt'), 'utf8');
  assert.match(report, /configured_device_visible=yes/);
  for (const text of [result.stdout, result.stderr, report]) {
    assert.ok(!text.includes('PRIVATE_DEVICE_DETAILS'));
    assert.ok(!text.includes(deviceID));
    assert.ok(!text.includes(teamID));
  }
  assert.equal(installs(f).length, 0);
});

test('doctor fails closed when devicectl cannot resolve the selected device', t => {
  const f = fixture(t);
  const result = f.doctor({ HUE_TEST_DETAILS_RESULT: '1' });
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /could not resolve the configured iPhone/);
  assert.doesNotMatch(result.stdout + result.stderr, /PRIVATE_DEVICE_DETAILS/);
  assert.ok(!fs.existsSync(path.join(f.derived, 'preflight.txt')));
  assert.equal(installs(f).length, 0);
});
