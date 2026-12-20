import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { basename, join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const here = fileURLToPath(new URL('.', import.meta.url))
const ids = ['AudioGate', 'EchoTail', 'PlaybackCheck', 'ReferenceGap', 'Trigger', 'MuseRoute',
    'TargetPreparation', 'TargetPlayback', 'TargetDelivery', 'StickyDelivery', 'SessionHandoff', 'DictationOutput']
if (process.argv.length !== 3) throw Error('node tests/voice-control/export.mjs <新しい出力ディレクトリ>')
const output = resolve(process.argv[2])
mkdirSync(output)

function scalar(s) {
    if (s === 'TRUE' || s === 'FALSE') return s === 'TRUE'
    if (/^-?\d+$/.test(s)) return Number(s)
    return s.startsWith('"') ? JSON.parse(s) : s
}

function parse(file) {
    const nodes = new Map(), initial = [], edges = []
    for (const line of readFileSync(file, 'utf8').split('\n')) {
        if (!/^-?\d/.test(line)) continue
        // Why: DOT uses signed 64-bit identifiers. Keep them as strings until assigning compact indices.
        const [, from, to, label] = /^(-?\d+)(?: -> (-?\d+))? \[label=("(?:[^"\\]|\\.)*")/.exec(line)
        const text = JSON.parse(label)
        if (to) {
            edges.push([from, to, text])
            continue
        }
        const values = {}
        for (const part of text.replace(/\n +/g, ' ').split('\n')) {
            const [, key, value] = /^\/\\ (\w+) = (.*)$/.exec(part)
            values[key] = scalar(value)
        }
        if (line.includes('style = filled')) initial.push(nodes.size)
        assert(!nodes.has(from))
        nodes.set(from, { index: nodes.size, values, next: new Map() })
    }
    return { nodes, initial, edges }
}

async function exportGraph(id) {
    const dir = id === 'StickyDelivery' ? resolve(here, '../../.claude/skills/verify-sticky-mode') : here
    const spec = join(dir, id + '.tla')
    const view = await import(pathToFileURL(join(dir, id + '.view.mjs')))
    const dot = join(output, id + '.dot')
    const stats = JSON.parse(execFileSync('everystate', ['-json', '-dump', 'dot,actionlabels', dot, spec], { encoding: 'utf8' }))
    assert(stats.status === 'ok' && stats.queue === 0 && stats.distinct > 0)
    const { nodes, initial, edges } = parse(dot)
    assert.equal(nodes.size, stats.distinct)
    assert.equal(edges.length + initial.length, stats.generated)
    const labels = [], actions = [], links = new Map()
    const index = (list, name) => {
        assert(typeof name === 'string' && name.length > 0)
        if (!list.includes(name)) list.push(name)
        return list.indexOf(name)
    }
    for (const n of nodes.values()) n.group = index(labels, view.state(n.values))
    let hidden = 0
    for (const [src, dst, action] of edges) {
        const a = nodes.get(src), b = nodes.get(dst)
        const name = view.step(action, a.values, b.values)
        const k = index(actions, name)
        const key = b.index + '/' + k
        if (!a.next.has(key)) a.next.set(key, [b.index, k, 0])
        a.next.get(key)[2]++
        if (a.group === b.group) { hidden++; continue }
        const edge = '  s' + a.group + ' --> s' + b.group + ': '
        if (!links.has(edge)) links.set(edge, new Set())
        links.get(edge).add(name)
    }
    const keys = Object.keys(nodes.values().next().value.values)
    const packed = [...nodes.values()].map(n => [n.group, keys.map(k => n.values[k]), [...n.next.values()]])
    const reached = new Set(initial)
    for (const i of reached) for (const [j] of packed[i][2]) reached.add(j)
    assert.equal(reached.size, stats.distinct)
    const lines = ['---', 'title: ' + JSON.stringify(view.title), '---', 'stateDiagram-v2']
    labels.forEach((name, i) => lines.push('  s' + i + ': ' + name))
    for (const i of new Set(initial.map(n => packed[n][0]))) lines.push('  [*] --> s' + i)
    for (const [edge, names] of links) lines.push(edge + [...names].join(' または '))
    writeFileSync(join(output, id + '.mmd'), lines.join('\n') + '\n')
    console.log(id, stats.distinct, edges.length, hidden)
    return { id, title: view.title, source: basename(spec), count: nodes.size, steps: edges.length,
        hidden, initial, labels, actions, keys, nodes: packed }
}

const graphs = []
for (const id of ids) graphs.push(await exportGraph(id))
const template = readFileSync(join(here, 'explore.html'), 'utf8')
const data = JSON.stringify(graphs).replaceAll('<', '\\u003c')
assert.equal(template.split('%%DATA%%').length, 2)
writeFileSync(join(output, 'VoiceSwitch-states.html'), template.replace('%%DATA%%', () => data))
