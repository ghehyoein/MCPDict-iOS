"""Package a pinned mcpdict-ipa-tts worker, models and notices for offline WebKit."""
import base64
import gzip
import json
from pathlib import Path
import subprocess
import sys
import tempfile

REVISION = '29b5c32a1f7d2d3a764857615482c688d5f715b6'
ORIGIN = 'https://github.com/ghehyoein/mcpdict-ipa-tts.git'


def build_voice(output):
    with tempfile.TemporaryDirectory() as temp:
        def git(*args):
            subprocess.run(['git', '-C', temp, *args], check=True)
        git('init', '-q')
        git('fetch', '-q', '--depth=1', ORIGIN, REVISION)
        git('checkout', '-q', '--detach', REVISION)
        package(Path(temp), output)


def package(root, output):
    dev = root / 'dev'
    sys.path.insert(0, str(dev))
    import build_html
    build_html.MODULES += ('mcpdict', 'sinoxenic', 'jyutping')
    # Upstream checks the hashes of the browser runtime, numpy, models and licenses.
    assets = build_html.resources()
    (output / 'IPA-LICENSE.txt').write_bytes(assets.pop('licenses'))
    worker = (dev / 'ipa.html.in').read_text().split('type="text/plain">', 1)[1].split('</script>', 1)[0]
    worker = worker.replace('from render import Reader,save', r'from render import Reader,save\nfrom mcpdict import readings')
    # Send data as values, never interpolate text from downloaded tables into code.
    worker = worker.replace('py.globals.set("ipa_input",data.ipa);',
                            'py.globals.set("request_json", JSON.stringify(data));')
    adapter = Path(__file__).with_name('ipa_oral.py').read_text() + '\ninstall()'
    init = 'r=Reader()")'
    if worker.count(init) != 1:
        raise ValueError('Check the upstream Reader initialization')
    worker = worker.replace(init, init + '; py.runPython(' + json.dumps(adapter) + ')')
    bridge = Path(__file__).with_name('ipa_request.py.in').read_text()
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
