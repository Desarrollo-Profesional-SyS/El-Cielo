<?php
/* ===========================================================================
   Cambiar el dominio en los archivos del sitio · Glamping El Cielo Adventures
   ---------------------------------------------------------------------------
   Cómo se usa: se sube a public_html, se abre EN EL DOMINIO NUEVO
   (https://tudominio.com/cambiar-dominio.php) y se toca el botón.

   Qué hace: busca la dirección vieja dentro de las páginas, guarda una copia
   de cada archivo que va a tocar y pone la dirección desde donde se abrió.
   Al terminar se borra solo. No toca la base de datos ni los correos.
   =========================================================================== */
const VIEJO = 'elcielotamaulipas.org';
const TIPOS = ['html', 'htm', 'js', 'json', 'xml', 'txt', 'css', 'webmanifest'];
const TOPE  = 40 * 1024 * 1024;

@set_time_limit(300);
@ini_set('memory_limit', '512M');
header('Content-Type: text/html; charset=utf-8');
header('Cache-Control: no-store');
header('X-Robots-Tag: noindex');

function h($t) { return htmlspecialchars((string) $t, ENT_QUOTES, 'UTF-8'); }

function pagina($titulo, $cuerpo) {
  echo '<!doctype html><html lang="es"><meta charset="utf-8">',
    '<meta name="viewport" content="width=device-width,initial-scale=1"><title>', h($titulo), '</title>',
    '<style>body{font:17px/1.55 system-ui,sans-serif;background:#FAF8EF;color:#26301a;margin:0;padding:24px}',
    'main{max-width:680px;margin:auto}h1{font-size:26px;line-height:1.2}table{border-collapse:collapse;width:100%}',
    'td,th{text-align:left;padding:9px 6px;border-bottom:1px solid #ddd8c4;overflow-wrap:anywhere}',
    'button{font:600 18px system-ui;background:#537919;color:#fff;border:0;border-radius:10px;padding:15px 24px;cursor:pointer}',
    'a{color:#40610f}.nota{background:#fff;border:1px solid #ddd8c4;border-radius:10px;padding:14px 16px}</style>',
    '<main><h1>', h($titulo), '</h1>', $cuerpo, '</main></html>';
  exit;
}

$raiz  = __DIR__;
$nuevo = strtolower(preg_replace(['/:\d+$/', '/^www\./i'], '', $_SERVER['HTTP_HOST'] ?? ''));
if (!preg_match('/^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z][a-z0-9-]*[a-z0-9]$/', $nuevo))
  pagina('Ábrelo con tu dominio', '<p>No reconozco la dirección desde donde se abrió esta página.</p>');
if ($nuevo === VIEJO)
  pagina('Este es el dominio de siempre', '<p>Abre esta página desde el dominio nuevo. Aquí no hay nada que cambiar.</p>');

/* Cambia el dominio viejo y, si antes se usó uno temporal de Hostinger, también
   ese. Respeta correos (algo@dominio) y subdominios (ftp.dominio). La segunda
   forma, con \., es la que se usa en las reglas de .htaccess. */
function cambiar($t, $nuevo, &$n) {
  $n = 0;
  $viejos = '(?:' . preg_quote(VIEJO, '~') . '|(?!' . preg_quote($nuevo, '~') . ')[a-z0-9-]+\.hostingersite\.com)';
  $r = preg_replace('~(?<![@\w.-])(?:www\.)?' . $viejos . '(?![\w-]|\.\w)~i', $nuevo, $t, -1, $a);
  if ($r === null) return null;
  $esc = '(?:' . preg_quote(str_replace('.', '\\.', VIEJO), '~') . '|(?!' .
    preg_quote(str_replace('.', '\\.', $nuevo), '~') . ')[a-z0-9-]+\\\\\.hostingersite\\\\\.com)';
  $r = preg_replace_callback('~(?<![@\w-])' . $esc . '(?![\w-])~i',
    function () use ($nuevo) { return str_replace('.', '\\.', $nuevo); }, $r, -1, $b);
  if ($r === null) return null;
  $n = $a + $b;
  return $r;
}

function buscar($raiz, $nuevo, &$saltados) {
  $lista = []; $saltados = [];
  $it = new RecursiveIteratorIterator(
    new RecursiveCallbackFilterIterator(
      new RecursiveDirectoryIterator($raiz, FilesystemIterator::SKIP_DOTS),
      function ($f) { return !$f->isLink() && !($f->isDir() && in_array($f->getFilename(), ['.git', 'node_modules'], true)); }),
    RecursiveIteratorIterator::LEAVES_ONLY, RecursiveIteratorIterator::CATCH_GET_CHILD);
  foreach ($it as $f) {
    $nombre = $f->getFilename();
    if ($nombre !== '.htaccess' && !in_array(strtolower($f->getExtension()), TIPOS, true)) continue;
    $rel = substr($f->getPathname(), strlen($raiz) + 1);
    if ($f->getSize() > TOPE) { $saltados[] = $rel; continue; }
    $t = @file_get_contents($f->getPathname());
    if ($t === false) { $saltados[] = $rel; continue; }
    if (cambiar($t, $nuevo, $n) === null) { $saltados[] = $rel; continue; }
    if ($n) $lista[$rel] = $n;
  }
  ksort($lista);
  return $lista;
}

$lista = buscar($raiz, $nuevo, $saltados);
$aviso = $saltados ? '<p class="nota"><b>No pude leer:</b> ' . h(implode(', ', $saltados)) . '</p>' : '';

if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'POST') {
  if (!$lista) pagina('No hay nada que cambiar',
    '<p>Ningún archivo menciona la dirección vieja.</p>' . $aviso .
    '<p>Ya puedes borrar <b>cambiar-dominio.php</b> de public_html.</p>');
  $filas = '';
  foreach ($lista as $r => $n) $filas .= '<tr><td>' . h($r) . '</td><td>' . $n . '</td></tr>';
  pagina('Cambiar la dirección del sitio',
    '<p>Dirección nueva: <b>' . h($nuevo) . '</b></p><p>Voy a actualizar ' . count($lista) .
    ' archivos y a guardar antes una copia de cada uno.</p><form method="post"><button>Cambiar a ' . h($nuevo) .
    '</button></form>' . $aviso . '<h2>Archivos</h2><table><tr><th>Archivo</th><th>Veces</th></tr>' . $filas . '</table>');
}

/* La copia va fuera de public_html, para que nadie la abra desde internet. */
$copia = dirname($raiz) . '/respaldo-dominio-' . date('Ymd-His') . '-' . bin2hex(random_bytes(2));
if ($lista && !@mkdir($copia, 0700, true))
  pagina('No cambié nada', '<p>No pude crear la copia de respaldo, así que no toqué ningún archivo. Mándame una captura de esta pantalla.</p>');

$bien = 0; $mal = $saltados;
foreach ($lista as $rel => $_) {
  $ruta = $raiz . '/' . $rel; $resp = $copia . '/' . $rel; $tmp = $ruta . '.nuevo-' . getmypid();
  if (!is_dir(dirname($resp))) @mkdir(dirname($resp), 0700, true);
  $t = @file_get_contents($ruta);
  $r = $t === false ? null : cambiar($t, $nuevo, $n);
  if ($r === null || !@copy($ruta, $resp) || filesize($resp) !== strlen($t)) { $mal[] = $rel; continue; }
  if (@file_put_contents($tmp, $r) !== strlen($r)) { @unlink($tmp); $mal[] = $rel; continue; }
  @chmod($tmp, fileperms($ruta) & 0777);
  if (!@rename($tmp, $ruta)) { @unlink($tmp); $mal[] = $rel; continue; }
  $bien++;
}

$enlaces = '';
foreach (['Página' => ['glamping/index.html', '/glamping/index.html'], 'Panel' => ['panel/index.html', '/panel/'],
          'Cotizaciones' => ['portal/pago.html', '/portal/pago.html'], 'Blog' => ['glamping/blog.html', '/glamping/blog.html'],
          'Fotos' => ['fotos/el-valle.jpg', '/fotos/el-valle.jpg']] as $que => $x)
  $enlaces .= '<tr><td>' . $que . '</td><td>' . (is_file($raiz . '/' . $x[0])
    ? '<a target="_blank" href="' . $x[1] . '">Abrir</a>' : 'No encontré ' . h($x[0])) . '</td></tr>';

$borrado = $mal ? false : @unlink(__FILE__);
pagina($mal ? 'Faltaron algunos archivos' : 'Listo, tu sitio ya usa ' . $nuevo,
  '<p>Actualicé <b>' . $bien . '</b> archivos.</p>' .
  ($mal ? '<p class="nota"><b>No pude cambiar:</b> ' . h(implode(', ', $mal)) . '<br>Mándame una captura de esta pantalla.</p>' : '') .
  '<h2>Revisa que abran</h2><table>' . $enlaces . '</table>' .
  '<p class="nota"><b>Falta un paso en el panel:</b> Ajustes › Portal del huésped › “Carpeta donde están las fotos”. Escribe:<br><b>https://' .
  h($nuevo) . '/fotos/</b></p>' .
  ($lista ? '<p>La copia de los archivos anteriores quedó en <b>' . h(basename($copia)) . '</b>, junto a public_html.</p>' : '') .
  ($borrado ? '<p>Este archivo ya se borró solo.</p>' : ($mal ? '' : '<p>Borra <b>cambiar-dominio.php</b> de public_html.</p>')));
