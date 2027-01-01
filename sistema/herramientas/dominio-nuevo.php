<?php
/* ===========================================================================
   Cambiar el dominio en los archivos del sitio · Glamping El Cielo Adventures
   ---------------------------------------------------------------------------
   Cómo se usa: se sube a public_html, se abre EN EL DOMINIO NUEVO
   (https://tudominio.com/dominio-nuevo.php) y se toca el botón.

   Qué hace: busca la dirección vieja dentro de las páginas, guarda una copia
   de cada archivo que va a tocar y pone la dirección desde donde se abrió.
   Si el sitio tiene WordPress, también cambia la dirección en la base MySQL
   de WordPress (con respaldo), porque si no la portada se regresa sola al
   dominio viejo. Al terminar se borra solo.
   No toca la base del panel (Supabase) ni los correos.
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
    $rel = str_replace('\\', '/', substr($f->getPathname(), strlen($raiz) + 1));
    $deWp = $rel === 'wp-config.php' || preg_match('~^wp-content/themes/.+\.php$~', $rel);
    // El programa de WordPress y sus complementos no se tocan: los de Hostinger
    // traen escrito "hostingersite.com" como parte de su código.
    if (preg_match('~^(wp-admin|wp-includes|wp-content/(plugins|mu-plugins|cache|litespeed|upgrade[^/]*))/~', $rel)) continue;
    if (!$deWp && $nombre !== '.htaccess' && !in_array(strtolower($f->getExtension()), TIPOS, true)) continue;
    if ($f->getSize() > TOPE) { $saltados[] = $rel; continue; }
    $t = @file_get_contents($f->getPathname());
    if ($t === false) { $saltados[] = $rel; continue; }
    if (cambiar($t, $nuevo, $n) === null) { $saltados[] = $rel; continue; }
    if ($n) $lista[$rel] = $n;
  }
  ksort($lista);
  return $lista;
}

/* ---- WordPress ---------------------------------------------------------
   Lee los datos de conexión de wp-config.php sin ejecutarlo. */
function datosWp($raiz) {
  $ruta = $raiz . '/wp-config.php';
  if (!is_file($ruta)) return null;
  $src = '';
  foreach (token_get_all((string) file_get_contents($ruta)) as $k)
    $src .= is_array($k) ? (in_array($k[0], [T_COMMENT, T_DOC_COMMENT], true) ? ' ' : $k[1]) : $k;
  $lit = '(\'(?:[^\'\\\\]|\\\\.)*\'|"(?:[^"\\\\]|\\\\.)*")';
  $valor = function ($x) {
    $d = substr($x, 1, -1);
    return $x[0] === "'" ? strtr($d, ['\\\\' => '\\', "\\'" => "'"]) : stripcslashes($d);
  };
  $c = [];
  foreach (['DB_NAME', 'DB_USER', 'DB_PASSWORD', 'DB_HOST'] as $n) {
    if (!preg_match('~define\s*\(\s*[\'"]' . $n . '[\'"]\s*,\s*' . $lit . '~is', $src, $m)) return ['error' => 'no entendí wp-config.php'];
    $c[$n] = $valor($m[1]);
  }
  $c['prefijo'] = preg_match('~\$table_prefix\s*=\s*' . $lit . '~s', $src, $m) ? $valor($m[1]) : 'wp_';
  if (!preg_match('/^\w+$/', $c['prefijo'])) return ['error' => 'no entendí wp-config.php'];
  return $c;
}

function conectarWp($c) {
  if (isset($c['error'])) return $c['error'];
  if (!class_exists('mysqli')) return 'este PHP no trae mysqli';
  mysqli_report(MYSQLI_REPORT_ERROR | MYSQLI_REPORT_STRICT);
  $host = $c['DB_HOST']; $puerto = null; $socket = null;
  if (preg_match('~^([^:]*):(\d+)?(?::?(/.+))?$~', $host, $m)) {
    $host = $m[1] ?: 'localhost'; $puerto = empty($m[2]) ? null : (int) $m[2]; $socket = $m[3] ?? null;
  }
  try {
    $db = new mysqli($host, $c['DB_USER'], $c['DB_PASSWORD'], $c['DB_NAME'], $puerto, $socket);
    $db->set_charset('utf8mb4');
    return $db;
  } catch (Throwable $e) { return 'no pude entrar a la base de WordPress (error ' . $e->getCode() . ')'; }
}

/* WordPress guarda listas en un formato que lleva el largo de cada texto. Se
   abre, se cambia y se vuelve a guardar; reemplazar a lo bruto lo rompería. */
function cambiarValor($v, $nuevo, &$n) {
  if (is_array($v)) {
    foreach ($v as $k => $x) $v[$k] = cambiarValor($x, $nuevo, $n);
    return $v;
  }
  if (!is_string($v)) return $v;
  if (preg_match('/^(a|s|O|C):\d+:/', $v)) {
    if (preg_match('/(^|[;{}])[OC]:\d+:"/', $v)) throw new RuntimeException('objeto');
    $a = @unserialize($v, ['allowed_classes' => false]);
    if ($a === false) throw new RuntimeException('dañado');
    return serialize(cambiarValor($a, $nuevo, $n));
  }
  $r = cambiar($v, $nuevo, $k);
  if ($r === null) throw new RuntimeException('largo');
  $n += $k;
  return $r;
}

function buscarWp($db, $pre, $nuevo, &$omitidos) {
  $omitidos = 0; $filas = [];
  foreach ([['options', 'option_id', ['option_value']], ['posts', 'ID', ['post_content', 'post_excerpt']],
            ['postmeta', 'meta_id', ['meta_value']], ['termmeta', 'meta_id', ['meta_value']],
            ['term_taxonomy', 'term_taxonomy_id', ['description']]] as $x) {
    $tabla = $pre . $x[0];
    if (!$db->query("SHOW TABLES LIKE '" . $db->real_escape_string(addcslashes($tabla, '_%')) . "'")->num_rows) continue;
    foreach ($x[2] as $col) {
      $q = $db->query("SELECT `{$x[1]}`, `$col` FROM `$tabla` WHERE `$col` LIKE '%" . VIEJO . "%' OR `$col` LIKE '%.hostingersite.com%'");
      while ($f = $q->fetch_row()) {
        $n = 0;
        try { $r = cambiarValor($f[1], $nuevo, $n); } catch (RuntimeException $e) { $omitidos++; continue; }
        if ($n) $filas[] = ['tabla' => $tabla, 'llave' => $x[1], 'id' => $f[0], 'columna' => $col, 'antes' => $f[1], 'despues' => $r];
      }
    }
  }
  return $filas;
}

$wp = datosWp($raiz); $db = null; $filasWp = []; $errorWp = ''; $omitidos = 0;
if ($wp) {
  $db = conectarWp($wp);
  if (is_string($db)) { $errorWp = $db; $db = null; }
  else try { $filasWp = buscarWp($db, $wp['prefijo'], $nuevo, $omitidos); }
  catch (Throwable $e) { $errorWp = 'no pude leer la base de WordPress (error ' . $e->getCode() . ')'; $filasWp = []; }
}
$notaWp = $errorWp ? '<p class="nota"><b>Ojo con la portada:</b> ' . h($errorWp) .
  '. Mientras eso siga así, la portada puede regresarse al dominio viejo. Mándame una captura de esta pantalla.</p>' : '';

$lista = buscar($raiz, $nuevo, $saltados);
$aviso = $saltados ? '<p class="nota"><b>No pude leer:</b> ' . h(implode(', ', $saltados)) . '</p>' : '';
$aviso .= $notaWp;

if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'POST') {
  if (!$lista && !$filasWp && !$errorWp) pagina('No hay nada que cambiar',
    '<p>Ningún archivo menciona la dirección vieja.</p>' . $aviso .
    '<p>Ya puedes borrar <b>' . h(basename(__FILE__)) . '</b> de public_html.</p>');
  $filas = $filasWp ? '<tr><td>Base de datos de WordPress (registros)</td><td>' . count($filasWp) . '</td></tr>' : '';
  foreach ($lista as $r => $n) $filas .= '<tr><td>' . h($r) . '</td><td>' . $n . '</td></tr>';
  pagina('Cambiar la dirección del sitio',
    '<p>Dirección nueva: <b>' . h($nuevo) . '</b></p><p>Voy a actualizar ' . count($lista) .
    ' archivos' . ($filasWp ? ' y ' . count($filasWp) . ' registros de WordPress' : '') . '. Antes guardo una copia de todo lo que cambio.</p><form method="post"><button>Cambiar a ' . h($nuevo) .
    '</button></form>' . $aviso . '<h2>Archivos</h2><table><tr><th>Archivo</th><th>Veces</th></tr>' . $filas . '</table>');
}

/* La copia va fuera de public_html, para que nadie la abra desde internet. */
$copia = dirname($raiz) . '/respaldo-dominio-' . date('Ymd-His') . '-' . bin2hex(random_bytes(2));
if (($lista || $filasWp) && !@mkdir($copia, 0700, true))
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

$bienWp = 0;
if ($filasWp) {
  $json = json_encode($filasWp, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_INVALID_UTF8_SUBSTITUTE);
  if ($json === false || @file_put_contents($copia . '/wordpress-antes.json', $json) !== strlen($json)) {
    $errorWp = 'no pude respaldar la base de WordPress, así que no la toqué';
  } else try {
    $db->begin_transaction();
    foreach ($filasWp as $f) {
      $q = $db->prepare("UPDATE `{$f['tabla']}` SET `{$f['columna']}` = ? WHERE `{$f['llave']}` = ?");
      $q->bind_param('ss', $f['despues'], $f['id']);
      $q->execute(); $bienWp++;
    }
    $db->commit();
  } catch (Throwable $e) {
    try { $db->rollback(); } catch (Throwable $e2) { }
    $bienWp = 0; $errorWp = 'no pude guardar en la base de WordPress (error ' . $e->getCode() . ')';
  }
}
if ($errorWp) $notaWp = '<p class="nota"><b>Ojo con la portada:</b> ' . h($errorWp) . '. Mándame una captura de esta pantalla.</p>';

$enlaces = is_file($raiz . '/index.php') || is_file($raiz . '/index.html')
  ? '<tr><td>Portada</td><td><a target="_blank" href="/">Abrir</a></td></tr>' : '';
foreach (['Página' => ['glamping/index.html', '/glamping/index.html'], 'Panel' => ['panel/index.html', '/panel/'],
          'Cotizaciones' => ['portal/pago.html', '/portal/pago.html'], 'Blog' => ['glamping/blog.html', '/glamping/blog.html'],
          'Fotos' => ['fotos/el-valle.jpg', '/fotos/el-valle.jpg']] as $que => $x)
  $enlaces .= '<tr><td>' . $que . '</td><td>' . (is_file($raiz . '/' . $x[0])
    ? '<a target="_blank" href="' . $x[1] . '">Abrir</a>' : 'No encontré ' . h($x[0])) . '</td></tr>';

$borrado = $mal || $errorWp ? false : @unlink(__FILE__);
pagina($mal || $errorWp ? 'Casi: faltó una parte' : 'Listo, tu sitio ya usa ' . $nuevo,
  '<p>Actualicé <b>' . $bien . '</b> archivos' . ($wp ? ' y <b>' . $bienWp . '</b> registros de WordPress' : '') . '.</p>' . $notaWp .
  ($omitidos ? '<p>' . $omitidos . ' registros de WordPress no se tocaron por su formato.</p>' : '') .
  ($wp ? '<p class="nota"><b>Si la portada todavía te manda al dominio viejo:</b> borra la caché en Hostinger (Rendimiento) y ábrela en una ventana de incógnito.</p>' : '') .
  ($mal ? '<p class="nota"><b>No pude cambiar:</b> ' . h(implode(', ', $mal)) . '<br>Mándame una captura de esta pantalla.</p>' : '') .
  '<h2>Revisa que abran</h2><table>' . $enlaces . '</table>' .
  '<p class="nota"><b>Falta un paso en el panel:</b> Ajustes › Portal del huésped › “Carpeta donde están las fotos”. Escribe:<br><b>https://' .
  h($nuevo) . '/fotos/</b></p>' .
  ($lista || $filasWp ? '<p>La copia de lo anterior quedó en <b>' . h(basename($copia)) . '</b>, junto a public_html.</p>' : '') .
  ($borrado ? '<p>Este archivo ya se borró solo.</p>' : ($mal || $errorWp ? '' : '<p>Borra <b>' . h(basename(__FILE__)) . '</b> de public_html.</p>')));
