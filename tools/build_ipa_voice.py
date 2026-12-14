"""Package the shared mcpdict-ipa-tts worker, models and notices for offline WebKit."""
import base64
import gzip
import json
import os
import re
from pathlib import Path
import subprocess
import sys
import tempfile

ORIGIN = 'https://github.com/ghehyoein/mcpdict-ipa-tts.git'


def build_voice(output):
    ref = os.environ.get('IPA_TTS_REVISION', 'refs/heads/main')
    if ref != 'refs/heads/main' and not re.fullmatch('[0-9a-f]{40}', ref):
        raise ValueError('IPA_TTS_REVISION must be a full commit SHA')
    with tempfile.TemporaryDirectory() as temp:
        def git(*args):
            subprocess.run(['git', '-C', temp, *args], check=True)
        git('init', '-q')
        git('fetch', '-q', '--depth=1', ORIGIN, ref)
        git('checkout', '-q', '--detach', 'FETCH_HEAD')
        revision = subprocess.check_output(['git', '-C', temp, 'rev-parse', 'HEAD'], text=True).strip()
        print('mcpdict-ipa-tts:', revision, flush=True)
        output.mkdir(parents=True, exist_ok=True)
        package(Path(temp), output, revision)


def package(root, output, revision):
    dev = root / 'dev'
    sys.path.insert(0, str(dev))
    import build_html
    # Upstream checks the hashes of the browser runtime, numpy, models and licenses.
    assets = build_html.resources(dictionary=True)
    source = f'Source: https://github.com/ghehyoein/mcpdict-ipa-tts/tree/{revision}\n\n'
    (output / 'IPA-REVISION.txt').write_text(revision + '\n', encoding='utf8')
    (output / 'IPA-LICENSE.txt').write_bytes(source.encode() + assets.pop('licenses'))
    worker = (dev / 'ipa.html.in').read_text().split('type="text/plain">', 1)[1].split('</script>', 1)[0]
    worker = worker.replace('from render import Reader,save', r'from render import Reader,save\nfrom dictionary_voice import synthesize')
    # Send data as values, never interpolate text from downloaded tables into code.
    worker = worker.replace('py.globals.set("ipa_input",data.ipa);',
                            'py.globals.set("request_json", JSON.stringify(data));')
    bridge = 'await synthesize(r, request_json)'
    if 'from dictionary_voice import synthesize' not in worker or 'py.globals.set("request_json"' not in worker:
        raise ValueError('Check the upstream dictionary worker interface')
    start = worker.index('const silent=')
    end = worker.index('const wav=', start)
    worker = worker[:start] + 'const silent=await py.runPythonAsync(' + json.dumps(bridge) + ');\n    ' + worker[end:]
    worker = worker.replace('ipa:data.ipa', 'id:data.id')
    worker = worker.replace('sessions[f]=await', 'tell(f); sessions[f]=await')
    worker = worker.replace('py=await loadPyodide', "tell('Pyodide'); py=await loadPyodide")
    start = worker.index('error:m?m[1]')
    worker = worker[:start] + 'error:String(e),' + worker[worker.index('fatal:!!data.assets', start):]
    # Run in the app's dedicated WebContent process. File-backed Web Workers
    # have opaque origins and can stall while loading WASM on iOS.
    runtimes = []
    for name in ('pyodide.js', 'pyodide.asm.js', 'ort.wasm.min.js'):
        code = assets.pop(name).decode('utf8')
        if '</script' in code.lower():
            raise ValueError('Unexpected script boundary in ' + name)
        runtimes.append('<script>' + code + '\n</script>')
    worker = worker[:worker.index('  for(const f of [')] + worker[worker.index('  ort.env.wasm.numThreads'):]
    worker = worker.replace('self.onmessage=async({data})=>', 'const renderIPA=async(data)=>')
    worker = worker.replace('postMessage(', 'emit(')
    worker = worker.replace('return new Response(await bytes(name)', 'tell(name); return new Response(await bytes(name)')
    worker = worker.replace('new Blob([unpacked]).stream()', 'new Response(unpacked).body')
    worker = worker.replace("URL.createObjectURL(new Blob([await bytes(name)],{type:'text/javascript'}))",
                            "'data:text/javascript;base64,'+encode(await bytes(name))")
    worker = worker.replace('Uint8Array.from(atob(encoded),c=>c.charCodeAt(0))', 'decode(encoded)')
    worker += """
function encode(bytes) {
  let str='';
  for(let i=0;i<bytes.length;i+=8192)str+=String.fromCharCode(...bytes.subarray(i,i+8192));
  return btoa(str);
}
function decode(encoded) {
  const str=atob(encoded), bytes=new Uint8Array(str.length);
  for(let i=0;i<str.length;i++)bytes[i]=str.charCodeAt(i);
  return bytes;
}
"""
    # Only local resources are available to the worker. Keep the large payload out
    # of the DOM and drop compressed assets as soon as initialization finishes.
    template = Path(__file__).with_name('ipa_worker.html').read_text()
    packed = {k: base64.b64encode(gzip.compress(v, compresslevel=3, mtime=0)).decode()
              for k, v in assets.items()}
    html = template.replace('<!--RUNTIMES-->', '\n'.join(runtimes))
    html = html.replace('/*WORKER*/', worker).replace('/*ASSETS*/', json.dumps(packed))
    (output / 'ipa-voice.html').write_text(html, encoding='utf8')


if __name__ == '__main__':
    build_voice(Path(sys.argv[1]))
