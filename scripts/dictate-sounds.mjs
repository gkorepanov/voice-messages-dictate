// Render the exact clicks auditioned in the design. Run from the repository root.
import { readFileSync, writeFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
const html = readFileSync('docs/dictate_hud.html', 'utf8')
const click = runInNewContext(html.slice(html.indexOf('function clickBuffer'), html.indexOf('async function pair')) + '\nclickBuffer')
const context = { sampleRate: 48000, createBuffer: (_, n) => {
  const x = new Float32Array(n)
  return { getChannelData: () => x }
}}
for (const soft of [true, false]) for (const release of [0, 1]) {
  const samples = click(context, soft, release).getChannelData(0)
  const data = Buffer.alloc(44 + samples.length * 2)
  const words = [0x46464952, data.length - 8, 0x45564157, 0x20746d66, 16, 0x10001, 48000, 96000, 0x100002, 0x61746164, data.length - 44]
  words.forEach((v, i) => data.writeUInt32LE(v, 4*i))
  // SoundPlaybackEngine applies 0.3 to built-in sounds.
  const gain = (soft ? 4 : 1) / 0.3
  samples.forEach((v, i) => data.writeInt16LE(Math.round(v * 32767 * gain), 44+2*i))
  const name = (soft ? 'soft' : 'key') + (release ? 'Stop' : 'Start')
  writeFileSync('VoiceInk/Resources/Sounds/' + name + '.wav', data)
}
