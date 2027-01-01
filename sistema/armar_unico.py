# -*- coding: utf-8 -*-
"""Junta panel/index.html + config.js + datos.js en un solo archivo para el hosting."""
import pathlib
base = pathlib.Path(__file__).parent / 'panel'
idx = (base / 'index.html').read_text(encoding='utf-8')
viejo = """<script src="https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.45.4/dist/umd/supabase.js"></script>
<script src="config.js?v=21"></script>
<script src="datos.js?v=21"></script>"""
assert idx.count(viejo) == 1, 'no encontré los enlaces a config.js y datos.js'
nuevo = ('<script src="https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.45.4/dist/umd/supabase.js"></script>\n'
         '<script>\n/* ===== config.js, incrustado ===== */\n'
         + (base / 'config.js').read_text(encoding='utf-8') + '\n</script>\n'
         '<script>\n/* ===== datos.js, incrustado ===== */\n'
         + (base / 'datos.js').read_text(encoding='utf-8') + '\n</script>')
salida = pathlib.Path(__file__).parent / 'elcielo-panel.html'
salida.write_text(idx.replace(viejo, nuevo), encoding='utf-8')
t = salida.read_text(encoding='utf-8')
print('%s · %.0f KB' % (salida.name, len(t.encode())/1024))
for k, v in [('config', 'nbnfqnrwwzjdgqocbzub'), ('datos', 'window.Datos = (function'),
             ('equipo', 'renderEquipo'), ('permisos', 'acomodarPorPermisos')]:
    print('  %-9s %s' % (k, 'SÍ' if v in t else 'NO'))
