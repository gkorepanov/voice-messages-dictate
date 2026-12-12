// Render the exact clicks auditioned in the design. Run from the repository root.
import { readFileSync, writeFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
const html = readFileSync('docs/dictate_hud.html', 'utf8')
const click = runInNewContext(html.slice(html.indexOf('function clickBuffer'), html.indexOf('async function pair')) + '\nclickBuffer')
const context = { sampleRate: 48000, createBuffer: (_, n) => {
  const x = new Float32Array(n)
  return { getChannelData: () => x }
}}
function writeClick(name, samples, soft) {
  const data = Buffer.alloc(44 + samples.length * 2)
  const words = [0x46464952, data.length - 8, 0x45564157, 0x20746d66, 16, 0x10001, 48000, 96000, 0x100002, 0x61746164, data.length - 44]
  words.forEach((v, i) => data.writeUInt32LE(v, 4*i))
  // SoundPlaybackEngine applies 0.3 to built-in sounds.
  const gain = (soft ? 4 : 1) / 0.3
  samples.forEach((v, i) => data.writeInt16LE(Math.round(v * 32767 * gain), 44+2*i))
  writeFileSync('VoiceInk/Resources/Sounds/' + name + '.wav', data)
}

for (const soft of [true, false]) for (const release of [0, 1]) {
  const name = (soft ? 'soft' : 'key') + (release ? 'Stop' : 'Start')
  writeClick(name, click(context, soft, release).getChannelData(0), soft)
}

// A falling pair of quieter taps. Leave the stop sound room to decay first.
const error = new Float32Array(context.sampleRate * 0.26)
for (const [release, delay, gain] of [[1, 0.06, 0.91], [0, 0.16, 0.56]]) {
  const tap = click(context, true, release).getChannelData(0)
  error.set(tap.map(sample => sample * gain), Math.round(context.sampleRate * delay))
}
writeClick('softError', error, true)
