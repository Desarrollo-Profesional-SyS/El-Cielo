/* =============================================================================
   El Cielo Adventures · Puente entre el panel y la base de datos
   -----------------------------------------------------------------------------
   El panel trabaja en memoria con un solo objeto de estado (S). Este archivo se
   encarga de dos cosas, y nada más:

     Datos.leerTodo()   → arma ese objeto S leyendo las tablas de Supabase.
     Datos.guardar(S)   → compara S con lo último que se guardó y manda a la
                          base únicamente lo que cambió.

   Guardar por diferencias importa: así dos personas pueden trabajar al mismo
   tiempo sin borrarse el trabajo, y guardar es rápido aunque haya miles de leads.

   MAPA (más abajo) es la traducción: qué nombre tiene cada cosa en el panel y
   qué nombre tiene en la base. Si se agrega un campo, se agrega ahí.
============================================================================= */
window.Datos = (function () {
  'use strict';

  let sb = null;             // cliente de Supabase
  let correoUsuario = null;  // quién está trabajando
  let yo = null;             // mi fila del equipo: dice qué puedo hacer
  let foto = {};             // última instantánea de lo guardado: foto[tabla][clave] = texto
  let ids = {};              // ids reales de la base: ids[tabla][clave] = id

  function cliente() {
    if (!sb) {
      if (!window.CONFIG || !window.CONFIG.url) throw new Error('Falta config.js');
      sb = window.supabase.createClient(window.CONFIG.url, window.CONFIG.key, {
        auth: { persistSession: true, autoRefreshToken: true }
      });
    }
    return sb;
  }

  /* ---------- ayudantes ---------- */
  const txt  = v => (v === undefined || v === null || v === '') ? null : String(v);
  const num  = v => (v === undefined || v === null || v === '' || isNaN(Number(v))) ? null : Number(v);
  const ent  = v => { const n = num(v); return n === null ? null : Math.round(n); };
  const bool = v => !!v;
  const fecha = v => {
    if (!v) return null;
    const s = String(v);
    if (/^\d{4}-\d{2}-\d{2}$/.test(s)) return s;
    if (/^\d{4}-\d{2}$/.test(s)) return s + '-01';   // '2026-10' -> primer día del mes
    return null;
  };
  const mesDe = v => v ? String(v).slice(0, 7) : null;   // '2026-10-01' -> '2026-10'
  const marca = (f, hora) => {
    const d = fecha(f); if (!d) return null;
    return d + 'T' + (/^\d{1,2}:\d{2}/.test(hora || '') ? String(hora).padStart(5, '0') : '12:00') + ':00';
  };
  const horaDe = m => m ? String(m).slice(11, 16) : null;

  // Quita las claves en null para no pisar valores por omisión de la base.
  function sinVacios(o) {
    const r = {};
    Object.keys(o).forEach(k => { if (o[k] !== null && o[k] !== undefined) r[k] = o[k]; });
    return r;
  }
  // Serialización estable, para poder comparar una fila con la anterior.
  function firma(o) {
    return JSON.stringify(Object.keys(o).sort().map(k => [k, o[k]]));
  }

  // Con qué texto sale la cotización por WhatsApp cuando todavía no se ha
  // guardado ninguno. Antes era texto vacío, y el mensaje salía en blanco.
  const PLANTILLA_INICIAL = [
    '¡Claro! Aquí va tu cotización 📸👇',
    '',
    '📍 {cabana}',
    '📅 {llegada} al {salida} · {noches}',
    '👥 {personas} personas',
    '',
    '{desglose}',
    '',
    '💵 Total: {total}',
    '🔒 Aparta tu fecha con {anticipo} ({pct} %) por transferencia o depósito; ' +
      'el resto lo pagas al llegar, por transferencia. No hay reembolsos.',
    '',
    '{fotos}',
    '',
    '{disponibilidad}',
    '¿Te aparto la fecha? 😊'
  ].join('\n');

  // Punto de partida de las respuestas rápidas. Se editan desde el panel y a
  // partir de ahí mandan las guardadas, no estas.
  const FAQ_INICIAL = () => ([
    { p: '¿Cuánto cuesta la cabaña?',
      r: 'Hola 😊 El precio depende de la cabaña, las fechas y cuántas personas vienen.\n\n¿Para qué fechas lo tienes pensado y cuántos serían? Con eso te paso el precio exacto 🌲' },
    { p: '¿Qué incluye?',
      r: 'La estancia incluye la cabaña completa con ropa de cama, toallas, baño y área para fogata 🔥\n\nLas actividades (senderismo, caballos, tours) y el transporte 4x4 se cotizan aparte.' },
    { p: '¿Se necesita 4x4 para llegar?',
      r: 'Sí 🚙 El camino a San José es de terracería y en temporada de lluvias solo sube camioneta 4x4.\n\nSi no tienes, nosotros te subimos: sale $1,500 el viaje redondo desde Gómez Farías.' },
    { p: '¿Cómo aparto?',
      r: 'Con un anticipo apartas la fecha, y el resto lo liquidas al llegar, por transferencia 🙌🏽\n\n¿Te paso los datos de pago?' },
    { p: '¿Hay señal o internet?',
      r: 'Casi no hay señal, y wifi no tenemos 📵\n\nEs parte de la experiencia: la gente baja diciendo que fue lo mejor. Te recomendamos avisar en casa antes de subir.' },
    { p: '¿Puedo llevar mi mascota?',
      r: '¡Claro! 🐶 Solo pedimos que no se suba a las camas y que recojan lo que haga.' },
    { p: '¿Qué llevo?',
      r: 'Ropa abrigadora (en la noche baja mucho la temperatura), zapato cerrado para caminar, lámpara, repelente y lo que quieran cocinar 🧥🔦\n\nAllá arriba no hay tienda, así que mejor subir con todo.' },
    { p: '¿Hay comida?',
      r: 'La cabaña tiene cocina equipada para que preparen lo suyo 🍳\n\nSi prefieren que les cocinemos, se puede acordar aparte.' },
    { p: '¿Y si llueve o tengo que cancelar?',
      r: 'Si avisas con tiempo te reagendamos la fecha sin problema 🙂\n\nEl anticipo no se devuelve, pero se respeta para cuando quieras venir.' }
  ]);

  /* ---------- listas cerradas de la base ---------- */
  const DESTINOS = ['San José', 'Gómez Farías', 'Camping', 'Tours', 'Evento', 'Sin definir'];
  // San José y el camping están arriba; Gómez Farías abajo. Lo demás no tiene
  // zona, que quiere decir "cualquier experiencia le aplica".
  const zonaDe = u => {
    const s = String(u || '').toLowerCase();
    if (s.indexOf('san jos') >= 0 || s.indexOf('camping') >= 0) return 'alta';
    if (s.indexOf('g') === 0 && s.indexOf('far') > 0) return 'baja';
    return null;
  };
  const ORIGENES = ['Anuncio Meta', 'Facebook / Instagram', 'Sitio web', 'Google', 'Recomendación', 'Airbnb', 'Otro'];
  const ESTADOS_LEAD = ['activo', 'reservo', 'cancelado', 'archivado'];
  const TIPOS_SEG = ['envio', 'respuesta', 'nota', 'cambio', 'migracion'];
  const FASES = ['planeacion', 'difusion', 'inscripciones', 'logistica', 'evento', 'cierre'];
  const COBROS = ['viaje', 'persona', 'grupo'];
  const PERIODOS = ['mes', 'trimestre'];
  const ESTADOS_RESERVA = ['apartada', 'liquidada', 'completada', 'cancelada'];
  const TIPOS_PAGO = ['anticipo', 'liquidacion', 'transporte', 'evento', 'otro'];
  const dentro = (v, lista, porOmision) => lista.indexOf(v) >= 0 ? v : porOmision;

  /* ---------- resolución de referencias entre tablas ---------- */
  // ref('cabanas', 3) -> el id real que tiene en la base la cabaña que el panel
  // llama 3. Si todavía no existe, devuelve null y la fila se guarda sin esa
  // referencia (se completa en el siguiente guardado).
  function ref(tabla, clave) {
    if (clave === null || clave === undefined || clave === '') return null;
    const m = ids[tabla]; if (!m) return null;
    const v = m[String(clave)];
    return v === undefined ? null : v;
  }

  /* =========================================================================
     MAPA · del panel a la base
     Orden importante: primero lo que otros apuntan (embudos, cabañas, eventos,
     leads) y después lo que apunta a ellos (seguimientos, pagos, inscritos...).
     ========================================================================= */
  const DIA_TAREAS = '2000-01-01';
  const MAPA = [
    { tabla: 'embudos', conflicto: 'id', devuelve: 'id', indexar: false,
      filas: S => (S.embudos || []).map((e, i) => ({
        clave: String(e.id),
        fila: { id: String(e.id), nombre: e.nombre || 'Embudo', descripcion: txt(e.descripcion),
                activo: e.activo !== false, orden: i + 1 } })) },

    { tabla: 'pasos_embudo', conflicto: 'embudo,codigo', devuelve: 'embudo, codigo', indexar: false,
      filas: S => (S.embudos || []).flatMap(e => (e.pasos || []).map((p, i) => ({
        clave: String(e.id) + '|' + String(p.codigo),
        fila: { embudo: String(e.id), codigo: String(p.codigo), nombre: p.nombre || 'Paso',
                plantilla: txt(p.plantilla), dias_espera: ent(p.dias_espera) || 0,
                dias_habiles: bool(p.dias_habiles),
                siguiente_si_contesta: txt(p.si), siguiente_si_no_contesta: txt(p.no),
                es_final: bool(p.es_final),
                cierra_como: p.es_final ? dentro(p.cierra_como, ESTADOS_LEAD, 'cancelado') : null,
                orden: ent(p.orden) || i + 1, activo: p.activo !== false,
                archivos: (p.archivos || []).map(String) } }))) },

    { tabla: 'cabanas', conflicto: 'clave',
      filas: S => ((S.catalogo || {}).cabanas || []).map(c => ({
        clave: String(c.id),
        fila: { clave: String(c.id), nombre: c.nombre || 'Cabaña',
                ubicacion: dentro(c.ubicacion, DESTINOS, 'Sin definir'),
                capacidad: ent(c.capacidad), personas_incluidas: ent(c.incluidas),
                precio_base: num(c.precioNoche), extra_persona: num(c.extraPersona),
                es_propia: c.esPropia !== false,
                propietario_id: c.propietarioId ? ref('proveedores', c.propietarioId) : null,
                // La zona sale de la ubicación, siempre. Antes no se escribía
                // nunca: se podía mover una cabaña a San José y la zona seguía
                // diciendo 'baja', así que las experiencias de la zona alta no
                // se le mostraban a ese huésped y nadie entendía por qué.
                zona: zonaDe(c.ubicacion),
                activa: c.activa !== false } })) },

    { tabla: 'temporadas', conflicto: 'clave',
      filas: S => ((S.catalogo || {}).temporadas || []).map(t => ({
        clave: String(t.id),
        fila: { clave: String(t.id), nombre: t.nombre || 'Temporada',
                desde: String(t.desde), hasta: String(t.hasta),
                factor: num(t.factor) || 1, activa: t.activa !== false } })) },

    { tabla: 'servicios', conflicto: 'clave',
      filas: S => {
        const c = S.catalogo || {};
        const uno = (lista, tipo) => (lista || []).map(s => ({
          clave: String(s.id),
          fila: { clave: String(s.id), tipo: tipo, nombre: s.nombre || 'Servicio',
                  precio: num(s.precio) || 0, cobro: dentro(s.por, COBROS, 'viaje'),
                  activo: s.activo !== false } }));
        return uno(c.transporte, 'transporte').concat(uno(c.actividades, 'actividad'));
      } },

    // OJO: cada tarea de la rutina se guarda con SU PROPIA clave, no con su
    // posición en la lista. Antes la clave era 'd-0', 'd-1'... es decir el
    // lugar que ocupaba. Si agregabas o quitabas una tarea, todas las de abajo
    // se recorrían y terminaban escribiéndose encima unas a otras: aparecían
    // tareas repetidas y los palomeos del día se iban a la tarea equivocada.
    { tabla: 'rutina_tareas', conflicto: 'clave',
      filas: S => {
        const r = S.rutina || {}; const out = [];
        const uno = (t, i, dia) => ({ clave: String(t.id),
          fila: { clave: String(t.id), tarea: String(t.tarea || ''), dia: dia,
                  orden: i + 1, activa: true } });
        (r.diario || []).forEach((t, i) => out.push(uno(t, i, null)));
        for (let d = 0; d <= 6; d++) (r[d] || []).forEach((t, i) => out.push(uno(t, i, d)));
        return out;
      } },

    { tabla: 'metas', conflicto: 'clave',
      filas: S => (S.metas || []).map(m => ({
        clave: String(m.id),
        fila: { clave: String(m.id), objetivo: m.objetivo || 'Objetivo',
                indicador: String(m.indicador), periodo: dentro(m.periodo, PERIODOS, 'mes'),
                desde: fecha(m.desde), valor_meta: num(m.meta) || 0,
                avance_manual: num(m.avance) } })) },

    { tabla: 'eventos', conflicto: 'clave',
      filas: S => (S.eventos || []).map(e => ({
        clave: String(e.id),
        fila: { clave: String(e.id), nombre: e.nombre || 'Evento', fecha: fecha(e.fecha),
                mes: mesDe(fecha(e.fecha)), lugar: txt(e.lugar),
                fecha_publicacion: fecha(e.publicacion), incluye: txt(e.incluye),
                costo: num(e.costo), precio_publico: num(e.precio), cupo: ent(e.cupo),
                respuesta_predeterminada: txt(e.respuesta), notas: txt(e.notas),
                estado: txt(e.estado) || 'planeado' } })) },

    { tabla: 'leads', conflicto: 'clave',
      filas: S => (S.leads || []).map(l => ({
        clave: String(l.id),
        fila: sinVacios({ clave: String(l.id), lada_pais: String(l.lada || '52'),
                celular: String(l.celular || ''), nombre: txt(l.nombre),
                destino: dentro(l.destino, DESTINOS, 'Sin definir'),
                interes_tours: bool(l.tours), mes_viaje: txt(l.mes),
                personas: ent(l.personas), noches: ent(l.noches), monto_cotizado: num(l.monto),
                origen: dentro(l.origen, ORIGENES, 'Otro'), embudo: String(l.embudo || 'cabanas'),
                paso_actual: txt(l.paso), fecha_paso: fecha(l.fechaPaso),
                proxima_fecha: fecha(l.proxima), comentarios: txt(l.comentarios),
                atiende: txt(l.atiende), creado_en: marca(l.creado) })
          /* enviado y estado se ponen aparte: son false/null válidos */
          , extra: { enviado: bool(l.enviado), estado: dentro(l.estado, ESTADOS_LEAD, 'activo') } })) },

    { tabla: 'seguimientos', conflicto: 'clave',
      filas: S => (S.leads || []).flatMap(l => (l.seguimientos || []).map((s, i) => ({
        clave: String(l.id) + '#' + i,
        fila: sinVacios({ clave: String(l.id) + '#' + i, lead_id: ref('leads', l.id),
                fecha: marca(s.fecha), tipo: dentro(s.tipo, TIPOS_SEG, 'nota'),
                embudo: String(s.embudo || l.embudo || 'cabanas'), paso: txt(s.paso),
                nota: txt(s.nota), usuario: txt(s.usuario) }),
        extra: { contesto: (s.contesto === true || s.contesto === false) ? s.contesto : null },
        requiere: ['lead_id'] }))) },

    { tabla: 'evento_tareas', conflicto: 'clave',
      filas: S => (S.eventos || []).flatMap(e => (e.tareas || []).map((t, i) => ({
        clave: String(e.id) + '#' + String(t.id),
        fila: sinVacios({ clave: String(e.id) + '#' + String(t.id), evento_id: ref('eventos', e.id),
                fase: dentro(t.fase, FASES, 'planeacion'), tarea: String(t.tarea || 'Tarea'),
                dias_antes: ent(t.dias_antes), fecha_limite: fecha(t.limite),
                responsable: txt(t.responsable), orden: i + 1 }),
        extra: { hecho: bool(t.hecho) },
        requiere: ['evento_id'] }))) },

    { tabla: 'inscripciones', conflicto: 'clave',
      filas: S => (S.eventos || []).flatMap(e => (e.inscritos || []).map(x => ({
        clave: String(e.id) + '#' + String(x.id),
        fila: sinVacios({ clave: String(e.id) + '#' + String(x.id), evento_id: ref('eventos', e.id),
                nombre: String(x.nombre || 'Inscrito'), lada_pais: String(x.lada || '52'),
                celular: txt(x.celular), precio: num(x.precio),
                alojamiento: txt(x.alojamiento), comentarios: txt(x.nota) }),
        requiere: ['evento_id'] }))) },

    { tabla: 'gastos_evento', conflicto: 'clave',
      filas: S => (S.eventos || []).flatMap(e => (e.gastos || []).map(g => ({
        clave: String(e.id) + '#' + String(g.id),
        fila: sinVacios({ clave: String(e.id) + '#' + String(g.id), evento_id: ref('eventos', e.id),
                concepto: String(g.concepto || 'Gasto'), monto: num(g.monto) || 0,
                fecha: fecha(g.fecha) }),
        requiere: ['evento_id'] }))) },

    { tabla: 'reservaciones', conflicto: 'clave',
      filas: S => (S.reservas || []).map(r => ({
        clave: String(r.id),
        fila: sinVacios({ clave: String(r.id), cabana_id: ref('cabanas', r.cabana),
                lead_id: r.leadId ? ref('leads', r.leadId) : null,
                nombre: String(r.nombre || 'Reserva'),
                lada_pais: txt(r.lada), celular: txt(r.celular),
                personas: ent(r.personas), hora_llegada: txt(r.hora),
                fecha_llegada: fecha(r.llegada), fecha_salida: fecha(r.salida),
                total: num(r.total), comentarios: txt(r.nota),
                origen: txt(r.origen) || 'Directa',
                estado_transporte: txt(r.transporteEstado),
                proveedor_transporte_id: r.transporteCon ? ref('proveedores', r.transporteCon) : null,
                monto_transporte: num(r.transporteMonto),
                dias_limpiar: ent(r.diasLimpiar),
                limpieza_por: txt(r.limpiezaPor), limpieza_en: marca(r.limpiezaEn) }),
        extra: { ocupa_transporte: !!r.ocupaTransporte,
                 limpieza_rapida: !!r.limpiezaRapida,
                 limpieza_hecha: !!r.limpiezaHecha,
                 borrador: !!r.borrador,
                 estado: dentro(r.estado, ESTADOS_RESERVA, 'apartada') } })) },

    { tabla: 'proveedores', conflicto: 'clave',
      filas: S => (S.proveedores || []).map(x => ({
        clave: String(x.id),
        fila: sinVacios({ clave: String(x.id), nombre: String(x.nombre || 'Proveedor'),
                tipo: txt(x.tipo) || 'otro', lada_pais: txt(x.lada) || '52',
                celular: txt(x.celular), notas: txt(x.notas) }),
        extra: { activo: x.activo !== false } })) },

    // Esta tabla NO tiene columna id (su llave es reservacion+paso), así que
    // hay que pedirle de vuelta la clave; pedirle "id" devolvía error 400 y
    // por eso palomear un pendiente de la reservación nunca se guardaba.
    { tabla: 'checklist_reserva', conflicto: 'reservacion_id,catalogo_id', devuelve: 'clave', indexar: false,
      filas: S => (S.reservas || []).flatMap(r => (r.checklist || []).map(t => ({
        clave: String(r.id) + '#' + String(t.id),
        fila: sinVacios({ clave: String(r.id) + '#' + String(t.id),
                reservacion_id: ref('reservaciones', r.id), catalogo_id: ent(t.id),
                hecho_en: marca(t.cuando), hecho_por: txt(t.por) }),
        extra: { hecho: !!t.hecho },
        requiere: ['reservacion_id', 'catalogo_id'] }))) },

    { tabla: 'gastos_reserva', conflicto: 'clave',
      filas: S => (S.reservas || []).flatMap(r => (r.gastos || []).map(g => ({
        clave: String(r.id) + '#' + String(g.id),
        fila: sinVacios({ clave: String(r.id) + '#' + String(g.id),
                reservacion_id: ref('reservaciones', r.id),
                concepto: String(g.concepto || 'Gasto'), monto: num(g.monto) || 0,
                fecha: fecha(g.fecha),
                proveedor_id: g.proveedorId ? ref('proveedores', g.proveedorId) : null,
                pagado_en: fecha(g.pagadoEn) }),
        extra: { pagado: !!g.pagado },
        requiere: ['reservacion_id'] }))) },

    { tabla: 'cotizaciones', conflicto: 'clave',
      filas: S => (S.cotizaciones || []).map(c => ({
        clave: String(c.id),
        fila: sinVacios({ clave: String(c.id), lead_id: ref('leads', c.leadId),
                cabana_id: ref('cabanas', c.cabana), llegada: fecha(c.llegada),
                salida: fecha(c.salida), personas: ent(c.personas) || 1,
                total: num(c.total) || 0, anticipo: num(c.anticipo) || 0,
                mensaje: txt(c.mensaje), creada_en: marca(c.fecha),
                creada_por: txt(c.por) }) })) },

    // Cada pago es un renglón propio, con su fecha y su concepto. Antes se
    // resumían en uno solo, y como del Excel vienen reservaciones con anticipo
    // Y liquidación por separado, editar el total habría duplicado el dinero.
    { tabla: 'pagos', conflicto: 'clave',
      filas: S => {
        const out = [];
        (S.reservas || []).forEach(r => (r.pagos || []).forEach(g => {
          out.push({ clave: String(g.id),
            fila: sinVacios({ clave: String(g.id), reservacion_id: ref('reservaciones', r.id),
                    monto: num(g.monto) || 0, tipo: dentro(g.tipo, TIPOS_PAGO, 'otro'),
                    fecha: fecha(g.fecha), metodo: txt(g.metodo), nota: txt(g.nota) }),
            requiere: ['reservacion_id'] });
        }));
        (S.eventos || []).forEach(e => (e.inscritos || []).forEach(x => (x.pagos || []).forEach(g => {
          out.push({ clave: String(g.id),
            fila: sinVacios({ clave: String(g.id),
                    inscripcion_id: ref('inscripciones', String(e.id) + '#' + String(x.id)),
                    monto: num(g.monto) || 0, tipo: dentro(g.tipo, TIPOS_PAGO, 'evento'),
                    fecha: fecha(g.fecha), metodo: txt(g.metodo), nota: txt(g.nota) }),
            requiere: ['inscripcion_id'] });
        })));
        return out;
      } },

    { tabla: 'bloqueos', conflicto: 'clave',
      filas: S => (S.bloqueos || []).map(b => ({
        clave: String(b.id),
        fila: sinVacios({ clave: String(b.id), cabana_id: ref('cabanas', b.cabanaId),
                desde: fecha(b.desde), hasta: fecha(b.hasta),
                motivo: txt(b.motivo), nota: txt(b.nota) }),
        requiere: ['cabana_id'] })) },

    { tabla: 'agenda_actividades', conflicto: 'clave',
      filas: S => (S.agenda || []).map(a => ({
        clave: String(a.id),
        fila: sinVacios({ clave: String(a.id), fecha: fecha(a.fecha),
                hora: /^\d{1,2}:\d{2}$/.test(a.hora || '') ? a.hora : null,
                servicio_id: ref('servicios', a.actividadId),
                nombre: String(a.nombre || 'Actividad'), personas: ent(a.personas),
                para: txt(a.para), nota: txt(a.nota) }) })) },

    { tabla: 'publicaciones', conflicto: 'clave',
      filas: S => (S.publicaciones || []).map(p => ({
        clave: String(p.id),
        fila: sinVacios({ clave: String(p.id), fecha: fecha(p.fecha), tipo: txt(p.tipo),
                tema: String(p.tema || 'Publicación'), canal: txt(p.canal),
                evento_id: p.eventoId ? ref('eventos', p.eventoId) : null,
                estado: txt(p.estado) || 'pendiente', liga: txt(p.liga) }) })) },

    { tabla: 'plan_dia', conflicto: 'fecha,clave', devuelve: 'fecha, clave', indexar: false,
      filas: S => {
        const out = [];
        Object.keys(S.dias || {}).forEach(f => {
          const items = (S.dias[f] || {}).items || {};
          Object.keys(items).forEach(k => {
            const it = items[k] || {};
            out.push({ clave: f + '|' + k,
              fila: sinVacios({ fecha: f, clave: k, hecho_en: it.hora ? marca(f, it.hora) : null,
                      hecho_por: txt(it.por),
                      evidencia_texto: txt((it.evidencia || {}).texto),
                      evidencia_url: txt((it.evidencia || {}).url),
                      evidencia_archivos: ((it.evidencia || {}).archivos || []) }),
              extra: { hecho: bool(it.hecho) } });
          });
        });
        // Lo que pasó con cada recordatorio (reprogramado, no aplica, notas…).
        // Va en esta misma tabla, con una fecha que nadie usa, para no tocar
        // la base. Un renglón por tarea: dos personas no se pisan.
        Object.keys(S.tareas || {}).forEach(k => {
          const x = S.tareas[k] || {}, ult = (x.hist || [])[(x.hist || []).length - 1] || {};
          out.push({ clave: DIA_TAREAS + '|' + k,
            fila: { fecha: DIA_TAREAS, clave: k, hecho: x.e === 'hecho' || x.e === 'na',
                    hecho_en: x.e ? (ult.t || null) : null, hecho_por: txt(ult.q),
                    evidencia_texto: JSON.stringify(Object.assign({}, x, { ev: undefined })),
                    evidencia_archivos: Array.isArray(x.ev) ? x.ev : [] } });
        });
        return out;
      } },

    { tabla: 'equipo', conflicto: 'correo', devuelve: 'correo', indexar: false,
      filas: S => (S.equipo || []).map(x => ({
        clave: String(x.correo).toLowerCase(),
        fila: { correo: String(x.correo).toLowerCase(), nombre: txt(x.nombre) },
        extra: { es_dueno: !!x.es_dueno, activo: x.activo !== false,
                 leads: !!x.leads, reservas: !!x.reservas, dinero: !!x.dinero,
                 eventos: !!x.eventos, metas: !!x.metas, embudos: !!x.embudos,
                 catalogos: !!x.catalogos, borrar: !!x.borrar } })) },

    { tabla: 'incidencias', conflicto: 'clave',
      filas: S => (S.incidencias || []).map(x => ({
        clave: String(x.id),
        fila: sinVacios({ clave: String(x.id), fecha: fecha(x.fecha),
                hora: /^\d{1,2}:\d{2}/.test(x.hora || '') ? x.hora : null,
                tipo: txt(x.tipo) || 'otro', gravedad: txt(x.gravedad) || 'media',
                cuenta: txt(x.cuenta), minutos: ent(x.minutos),
                lead_id: x.leadId ? ref('leads', x.leadId) : null,
                reservacion_id: x.reservaId ? ref('reservaciones', x.reservaId) : null,
                nota: txt(x.nota), resuelta_en: fecha(x.resueltaEn),
                resuelta_por: txt(x.resueltaPor), creada_por: txt(x.creadaPor) }),
        extra: { resuelta: !!x.resuelta } })) },

    // El blog. El cuerpo se guarda tal cual se escribió; la liga es lo que
    // va en la dirección y no se repite. 'vistas' NO se manda: lo lleva la
    // página pública sola, y si el panel lo pisara se perdería la cuenta.
    { tabla: 'blog_entradas', conflicto: 'clave',
      filas: S => (S.blog || []).map(x => ({
        clave: String(x.id),
        fila: { clave: String(x.id), liga: String(x.liga || x.id),
                titulo: String(x.titulo || 'Sin t\u00edtulo'),
                resumen: txt(x.resumen), cuerpo: String(x.cuerpo || ''),
                foto: txt(x.foto),
                etiquetas: Array.isArray(x.etiquetas) ? x.etiquetas : [],
                estado: dentro(x.estado, ['borrador', 'publicada'], 'borrador'),
                autor: txt(x.autor) } })) },

    { tabla: 'ajustes', conflicto: 'clave', devuelve: 'clave', indexar: false,
      filas: S => {
        const c = S.catalogo || {};
        return [
          { clave: 'anticipo_pct', fila: { clave: 'anticipo_pct', valor: num(c.anticipoPct) || 30 } },
          { clave: 'plantilla_cotizacion', fila: { clave: 'plantilla_cotizacion', valor: c.plantilla || '' } },
          { clave: 'contadores', fila: { clave: 'contadores',
              valor: { sig: S.sig || 1, sigE: S.sigE || 1, sigM: S.sigM || 1, sigX: S.sigX || 100 } } },
          { clave: 'preguntas_frecuentes', fila: { clave: 'preguntas_frecuentes',
              valor: (S.faq || []) } },
          { clave: 'fotos_carrusel', fila: { clave: 'fotos_carrusel',
              valor: (S.fotos || []).filter(x => String(x.archivo || '').trim())
                       .map(x => ({ archivo: String(x.archivo).trim(), pie: String(x.pie || '') })) } },
          { clave: 'fotos_base', fila: { clave: 'fotos_base',
              valor: String(S.fotosBase || CONFIG.sitio + '/fotos/') } },
          { clave: 'avisos_franja', fila: { clave: 'avisos_franja',
              valor: (S.avisos || []).filter(a => String(a.texto || '').trim())
                       .map(a => ({ texto: String(a.texto).trim(), hasta: a.hasta || null })) } },
          // Los tres recordatorios del huésped y la lista de los ya mandados.
          // Viven en ajustes a propósito: así no hizo falta tocar la base.
          { clave: 'recordatorios_texto', fila: { clave: 'recordatorios_texto',
              valor: (S.recordatorios && typeof S.recordatorios === 'object') ? S.recordatorios : {} } },
          { clave: 'recordatorios_enviados', fila: { clave: 'recordatorios_enviados',
              valor: Array.isArray(S.recordatoriosHechos) ? S.recordatoriosHechos.map(String) : [] } }
        // Comisiones, costos y gastos fijos. Solo viaja si ya se capturó algo
        // y si esta persona puede ver dinero; si no, ni se menciona.
        ].concat(S.finanzas ? [{ clave: 'finanzas', fila: { clave: 'finanzas', valor: S.finanzas } }] : [])
        // Las reglas de recordatorios que se cambiaron. Las de fábrica no se guardan.
         .concat(S.motor ? [{ clave: 'motor_reglas', fila: { clave: 'motor_reglas', valor: S.motor } }] : []);
      } }
  ];

  /* =========================================================================
     Guardar: manda solo lo que cambió
     ========================================================================= */
  // Cómo borrar de cada tabla (la mayoría por la columna clave).
  const BORRAR = {
    embudos: (q, claves) => q.in('id', claves),
    equipo: (q, claves) => q.in('correo', claves),
    pasos_embudo: null,   // clave compuesta: se borra una por una
    plan_dia: null
  };

  // Reconoce un "no tienes permiso" de la base, en sus varias formas.
  function sinPermiso(error) {
    const m = (error && (error.message || '')) + ' ' + (error && error.code || '');
    return /row-level security|permission denied|42501|violates row-level/i.test(m);
  }

  async function guardarTabla(spec, S) {
    const c = cliente();
    const lista = spec.filas(S).map(x => ({
      clave: x.clave,
      fila: Object.assign({}, x.fila, x.extra || {}),
      requiere: x.requiere || []
    }));

    // Las filas que todavía no pueden guardarse porque les falta una referencia
    // (por ejemplo un seguimiento cuyo lead es nuevo) se dejan para la siguiente
    // vuelta, cuando el lead ya tenga su id.
    const listas = lista.filter(x => !x.requiere.some(k => x.fila[k] === null || x.fila[k] === undefined));
    const esperando = lista.length - listas.length;

    const antes = foto[spec.tabla] || {};
    const ahora = {}; const cambiadas = [];
    listas.forEach(x => {
      const f = firma(x.fila);
      ahora[x.clave] = f;
      if (antes[x.clave] !== f) cambiadas.push(x.fila);
    });
    // Solo se borra lo que estaba y ya no está. Lo que nunca se pudo guardar
    // (esperando una referencia) no cuenta como borrado.
    const aBorrar = Object.keys(antes).filter(k => !(k in ahora) && !lista.some(x => x.clave === k));

    let escritas = 0;
    for (let i = 0; i < cambiadas.length; i += 200) {
      const lote = cambiadas.slice(i, i + 200);
      const { data, error } = await c.from(spec.tabla)
        .upsert(lote, { onConflict: spec.conflicto })
        .select(spec.devuelve || 'id, clave');
      // Si esta persona no tiene permiso sobre esta tabla, no es un fallo del
      // sistema: simplemente no le toca. Se salta y se sigue con lo demás.
      if (error && sinPermiso(error)) return { tabla: spec.tabla, escritas: 0, borradas: 0, esperando: 0, vetada: true };
      if (error) throw new Error(spec.tabla + ': ' + error.message);
      escritas += lote.length;
      // Guardar los ids reales para que los hijos puedan apuntar a ellos.
      if (spec.indexar !== false) {
        ids[spec.tabla] = ids[spec.tabla] || {};
        (data || []).forEach(f => { ids[spec.tabla][String(f.clave)] = f.id; });
      }
    }

    if (aBorrar.length) {
      if (spec.tabla === 'pasos_embudo') {
        for (const k of aBorrar) {
          const [emb, cod] = k.split('|');
          const { error } = await c.from('pasos_embudo').delete().eq('embudo', emb).eq('codigo', cod);
          if (error) throw new Error('pasos_embudo: ' + error.message);
        }
      } else if (spec.tabla === 'plan_dia') {
        for (const k of aBorrar) {
          const i = k.indexOf('|');
          const { error } = await c.from('plan_dia').delete()
            .eq('fecha', k.slice(0, i)).eq('clave', k.slice(i + 1));
          if (error) throw new Error('plan_dia: ' + error.message);
        }
      } else {
        let q = c.from(spec.tabla).delete();
        q = BORRAR[spec.tabla] ? BORRAR[spec.tabla](q, aBorrar) : q.in('clave', aBorrar);
        const { error } = await q;
        if (error && sinPermiso(error)) return { tabla: spec.tabla, escritas: 0, borradas: 0, esperando: 0, vetada: true };
        if (error) throw new Error(spec.tabla + ': ' + error.message);
      }
    }

    foto[spec.tabla] = ahora;
    return { tabla: spec.tabla, escritas: escritas, borradas: aBorrar.length, esperando: esperando };
  }

  // Guardar NO se detiene en el primer problema.
  //
  // Antes, si una sola tabla fallaba, el error cortaba todo el guardado y lo
  // de después ni se intentaba. Bastaba una reservación encimada desde el
  // Excel —que ni siquiera se estaba editando— para que un precio cambiado en
  // Ajustes tampoco se guardara. Desde afuera: "el sistema no guarda nada".
  //
  // Ahora cada tabla se intenta por su cuenta. Lo que se pueda guardar, se
  // guarda. Al final se avisa qué falló y por qué, con nombre y apellido.
  async function guardar(S) {
    const resumen = [], problemas = []; let faltan = 0;
    for (const spec of MAPA) {
      try {
        const r = await guardarTabla(spec, S);
        if (r.escritas || r.borradas) resumen.push(r);
        faltan += r.esperando;
      } catch (e) {
        problemas.push({ tabla: spec.tabla, mensaje: String(e.message || e) });
      }
    }
    // Segunda vuelta solo si quedó algo esperando el id de su padre.
    if (faltan > 0) {
      for (const spec of MAPA) {
        try {
          if (!spec.filas(S).some(x => (x.requiere || []).length)) continue;
          const r = await guardarTabla(spec, S);
          if (r.escritas || r.borradas) resumen.push(r);
        } catch (e) {
          if (!problemas.some(p => p.tabla === spec.tabla))
            problemas.push({ tabla: spec.tabla, mensaje: String(e.message || e) });
        }
      }
    }
    if (problemas.length) {
      const e = new Error(problemas.map(p => p.mensaje).join(' · '));
      e.problemas = problemas;         // para que el panel diga QUÉ no se guardó
      e.loDemasSeGuardo = true;        // y que no asuste de más
      throw e;
    }
    return resumen;
  }

  /* =========================================================================
     Leer: arma el estado del panel desde la base
     ========================================================================= */
  // Supabase entrega como máximo 1000 filas por consulta. Los leads del Excel
  // son más de mil, así que se piden por tandas hasta que ya no venga nada.
  // Con qué orden se pide cada tabla. ESTO IMPORTA MÁS DE LO QUE PARECE:
  // si no se pide un orden, la base devuelve las filas en el orden en que
  // están guardadas por dentro, y ese orden CAMBIA cada vez que se modifica
  // una fila (la modificada se va al final). O sea que cambiabas el precio de
  // una cabaña, recargabas, y esa cabaña ya no estaba donde estaba: parecía
  // que no se había guardado. Además, al leer por tandas de 1000 sin orden se
  // pueden repetir o perder filas. Por eso ahora todas las tablas se piden
  // ordenadas, y siempre por algo que no se repite.
  const ORDEN = {
    leads: ['creado_en', 'id'],
    embudos: ['orden', 'id'],
    pasos_embudo: ['embudo', 'orden', 'codigo'],
    plan_dia: ['fecha', 'clave'],
    ajustes: ['clave'],
    equipo: ['correo'],
    checklist_reserva: ['reservacion_id', 'catalogo_id']
  };

  async function todas(tabla, orden) {
    const c = cliente(); const out = []; const tanda = 1000;
    const cols = [].concat(orden || ORDEN[tabla] || ['id']);
    for (let desde = 0; ; desde += tanda) {
      let q = c.from(tabla).select('*').range(desde, desde + tanda - 1);
      cols.forEach(col => { q = q.order(col, { ascending: true }); });
      const { data, error } = await q;
      if (error) throw new Error('No se pudo leer ' + tabla + ': ' + error.message);
      out.push.apply(out, data || []);
      if (!data || data.length < tanda) return out;
    }
  }

  // El identificador que usa el panel es siempre la clave guardada en la base.
  const idDe = f => String(f.clave !== null && f.clave !== undefined ? f.clave : f.id);
  // Para los hijos, la parte de la clave después del '#'.
  const hijo = f => { const s = idDe(f); const i = s.lastIndexOf('#'); return i < 0 ? s : s.slice(i + 1); };

  async function leerTodo() {
    const t = {};
    const nombres = ['embudos', 'pasos_embudo', 'cabanas', 'temporadas', 'servicios', 'rutina_tareas',
                     'metas', 'eventos', 'leads', 'seguimientos', 'evento_tareas', 'inscripciones',
                     'gastos_evento', 'reservaciones', 'cotizaciones', 'pagos', 'bloqueos',
                     'agenda_actividades', 'publicaciones', 'plan_dia', 'ajustes', 'equipo',
                     'proveedores', 'checklist_catalogo', 'checklist_reserva', 'gastos_reserva',
                     'incidencias', 'archivos', 'blog_entradas'];
    // En paralelo: tarda lo que la consulta más lenta, no la suma de todas.
    const res = await Promise.all(nombres.map(n => todas(n)));
    nombres.forEach((n, i) => { t[n] = res[i]; });
    // La biblioteca llega con la migración 029. Si todavía no se corre, el
    // panel abre igual y la pestaña Contenidos dice qué falta.
    let contenidos = null;
    try { contenidos = await todas('contenidos'); }
    catch (e) { if (!/does not exist|schema cache|could not find/i.test(e.message)) throw e; }

    // ids reales, para resolver referencias al guardar
    nombres.forEach(n => {
      if (n === 'plan_dia' || n === 'ajustes' || n === 'equipo') return;
      if (n === 'checklist_reserva') return;   // su llave es compuesta
      ids[n] = {};
      t[n].forEach(f => {
        const k = n === 'embudos' ? String(f.id)
                : n === 'pasos_embudo' ? f.embudo + '|' + f.codigo
                : idDe(f);
        ids[n][k] = f.id;
      });
    });
    const porId = {};
    nombres.forEach(n => { porId[n] = {}; t[n].forEach(f => { porId[n][f.id] = f; }); });

    const ajuste = (k, pord) => {
      const f = t.ajustes.find(a => a.clave === k);
      return f && f.valor !== null && f.valor !== undefined ? f.valor : pord;
    };

    /* ---- embudos con sus pasos ---- */
    const embudos = t.embudos.sort((a, b) => (a.orden || 0) - (b.orden || 0)).map(e => ({
      id: String(e.id), nombre: e.nombre, descripcion: e.descripcion || '', activo: e.activo !== false,
      pasos: t.pasos_embudo.filter(p => p.embudo === e.id)
        .sort((a, b) => (a.orden || 0) - (b.orden || 0))
        .map(p => ({ codigo: p.codigo, nombre: p.nombre, plantilla: p.plantilla || '',
                     dias_espera: p.dias_espera, dias_habiles: !!p.dias_habiles,
                     si: p.siguiente_si_contesta, no: p.siguiente_si_no_contesta,
                     es_final: !!p.es_final, cierra_como: p.cierra_como,
                     archivos: Array.isArray(p.archivos) ? p.archivos.map(String) : [],
                     orden: p.orden, activo: p.activo !== false }))
    }));

    /* ---- catálogo ---- */
    const catalogo = {
      cabanas: t.cabanas.filter(c => c.activa !== false).map(c => ({
        id: idDe(c), nombre: c.nombre, ubicacion: c.ubicacion, incluidas: c.personas_incluidas || 1,
        capacidad: c.capacidad || 1, precioNoche: Number(c.precio_base || 0),
        extraPersona: Number(c.extra_persona || 0),
        // De quién es. Si no es propia, hay que preguntarle al dueño antes
        // de confirmarle nada a nadie.
        esPropia: c.es_propia !== false,
        propietarioId: (porId.proveedores[c.propietario_id] ? idDe(porId.proveedores[c.propietario_id]) : null),
        zona: c.zona || '' })),
      temporadas: t.temporadas.filter(x => x.activa !== false).map(x => ({
        id: idDe(x), nombre: x.nombre, desde: x.desde, hasta: x.hasta, factor: Number(x.factor || 1) })),
      transporte: t.servicios.filter(s => s.tipo === 'transporte' && s.activo !== false).map(s => ({
        id: idDe(s), nombre: s.nombre, precio: Number(s.precio || 0), por: s.cobro })),
      actividades: t.servicios.filter(s => s.tipo === 'actividad' && s.activo !== false).map(s => ({
        id: idDe(s), nombre: s.nombre, precio: Number(s.precio || 0), por: s.cobro })),
      anticipoPct: Number(ajuste('anticipo_pct', 30)),
      plantilla: String(ajuste('plantilla_cotizacion', '') || PLANTILLA_INICIAL)
    };

    /* ---- leads con su historial ---- */
    // La base guarda la hora en UTC. Para contar "qué pasó hoy" se usa el día
    // de aquí (Tamaulipas): un lead de las 8 de la noche es de hoy, no de mañana.
    const fechaLocal = v => {
      if (!v) return '';
      const s = String(v);
      if (s.length <= 10) return s;
      const d = new Date(s);
      if (isNaN(d)) return s.slice(0, 10);
      return d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0');
    };
    const segPorLead = {};
    t.seguimientos.sort((a, b) => String(a.fecha).localeCompare(String(b.fecha))).forEach(s => {
      (segPorLead[s.lead_id] = segPorLead[s.lead_id] || []).push({
        fecha: fechaLocal(s.fecha), tipo: s.tipo, paso: s.paso,
        contesto: s.contesto, nota: s.nota || '', usuario: s.usuario || '', embudo: s.embudo });
    });
    const leads = t.leads.map(l => ({
      id: idDe(l), embudo: l.embudo || 'cabanas', nombre: l.nombre || '', celular: l.celular,
      lada: l.lada_pais || '52', destino: l.destino, tours: !!l.interes_tours,
      personas: l.personas, noches: l.noches, mes: l.mes_viaje || '',
      monto: l.monto_cotizado === null ? 0 : Number(l.monto_cotizado), origen: l.origen,
      paso: l.paso_actual, enviado: !!l.enviado,
      fechaPaso: l.fecha_paso, proxima: l.proxima_fecha, estado: l.estado,
      creado: fechaLocal(l.creado_en), comentarios: l.comentarios || '',
      atiende: l.atiende || '', seguimientos: segPorLead[l.id] || [], reserva: null
    }));

    /* ---- eventos con tareas, inscritos y gastos ---- */
    const pagosPorInscripcion = {}, pagosPorReserva = {};
    t.pagos.forEach(p => {
      const g = { id: idDe(p), monto: Number(p.monto || 0), tipo: p.tipo || 'otro',
                  fecha: p.fecha, metodo: p.metodo || '', nota: p.nota || '',
                  // Sólo lo validado cuenta como dinero en el tablero; un comprobante por revisar, no.
                  estado: p.estado || 'validado' };
      if (p.reservacion_id) (pagosPorReserva[p.reservacion_id] = pagosPorReserva[p.reservacion_id] || []).push(g);
      else if (p.inscripcion_id) (pagosPorInscripcion[p.inscripcion_id] = pagosPorInscripcion[p.inscripcion_id] || []).push(g);
    });
    const suma = l => (l || []).reduce((a, x) => a + (x.monto || 0), 0);
    const eventos = t.eventos.map(e => ({
      id: idDe(e), nombre: e.nombre, fecha: e.fecha, lugar: e.lugar || '',
      precio: Number(e.precio_publico || 0), costo: Number(e.costo || 0), cupo: e.cupo || 0,
      estado: e.estado || 'planeado', incluye: e.incluye || '',
      publicacion: e.fecha_publicacion, respuesta: e.respuesta_predeterminada || '',
      notas: e.notas || '',
      tareas: t.evento_tareas.filter(x => x.evento_id === e.id)
        .sort((a, b) => (a.orden || 0) - (b.orden || 0))
        .map(x => ({ id: hijo(x), fase: x.fase, tarea: x.tarea, dias_antes: x.dias_antes,
                     limite: x.fecha_limite, responsable: x.responsable || '', hecho: !!x.hecho })),
      inscritos: t.inscripciones.filter(x => x.evento_id === e.id).map(x => ({
        id: hijo(x), nombre: x.nombre, celular: x.celular || '', lada: x.lada_pais || '52',
        alojamiento: x.alojamiento || '', precio: Number(x.precio || 0),
        pagos: pagosPorInscripcion[x.id] || [], pagado: suma(pagosPorInscripcion[x.id]),
        nota: x.comentarios || '' })),
      gastos: t.gastos_evento.filter(x => x.evento_id === e.id).map(x => ({
        id: hijo(x), concepto: x.concepto, monto: Number(x.monto || 0), fecha: x.fecha }))
    }));

    /* ---- lo demás ---- */
    const incidencias = t.incidencias.map(x => ({
      id: idDe(x), fecha: x.fecha, hora: (x.hora || '').slice(0, 5),
      tipo: x.tipo || 'otro', gravedad: x.gravedad || 'media',
      cuenta: x.cuenta || '', minutos: x.minutos,
      leadId: (porId.leads[x.lead_id] ? idDe(porId.leads[x.lead_id]) : null),
      reservaId: (porId.reservaciones[x.reservacion_id] ? idDe(porId.reservaciones[x.reservacion_id]) : null),
      nota: x.nota || '', resuelta: !!x.resuelta,
      resueltaEn: x.resuelta_en, resueltaPor: x.resuelta_por || '',
      creadaPor: x.creada_por || ''
    })).sort((a, b) => String(b.fecha).localeCompare(String(a.fecha)));

    const metas = t.metas.map(m => ({
      id: idDe(m), objetivo: m.objetivo, indicador: m.indicador, periodo: m.periodo,
      desde: mesDe(m.desde), meta: Number(m.valor_meta || 0),
      avance: m.avance_manual === null ? 0 : Number(m.avance_manual) }));

    const bloqueos = t.bloqueos.map(b => ({
      id: idDe(b), cabanaId: (porId.cabanas[b.cabana_id] ? idDe(porId.cabanas[b.cabana_id]) : null),
      desde: b.desde, hasta: b.hasta, motivo: b.motivo || '', nota: b.nota || '' }));

    const proveedores = t.proveedores.map(x => ({
      id: idDe(x), nombre: x.nombre, tipo: x.tipo || 'otro',
      lada: x.lada_pais || '52', celular: x.celular || '',
      notas: x.notas || '', activo: x.activo !== false }));

    // El checklist que trae el sistema: 12 pasos en antes / durante / después.
    const checklistCatalogo = t.checklist_catalogo
      .filter(c => c.activo !== false)
      .sort((a, b) => (a.orden || 0) - (b.orden || 0))
      .map(c => ({ id: c.id, momento: c.momento, tarea: c.tarea, critica: !!c.critica }));

    const chkPorReserva = {};
    t.checklist_reserva.forEach(c => {
      (chkPorReserva[c.reservacion_id] = chkPorReserva[c.reservacion_id] || {})[c.catalogo_id] = c;
    });
    const gastosPorReserva = {};
    t.gastos_reserva.forEach(g => { (gastosPorReserva[g.reservacion_id] = gastosPorReserva[g.reservacion_id] || []).push(g); });

    const reservas = t.reservaciones.map(r => {
      const marcas = chkPorReserva[r.id] || {};
      return {
        id: idDe(r), cabana: (porId.cabanas[r.cabana_id] ? idDe(porId.cabanas[r.cabana_id]) : null),
        leadId: (porId.leads[r.lead_id] ? idDe(porId.leads[r.lead_id]) : null),
        nombre: r.nombre, lada: r.lada_pais || '52', celular: r.celular || '',
        personas: r.personas, hora: r.hora_llegada || '',
        llegada: r.fecha_llegada, salida: r.fecha_salida,
        total: Number(r.total || 0),
        pagos: pagosPorReserva[r.id] || [], pagado: suma(pagosPorReserva[r.id]),
        origen: r.origen || 'Directa', nota: r.comentarios || '',
        estado: r.estado || 'apartada',
        folio: r.folio || '',
        borrador: !!r.borrador,
        creado: fechaLocal(r.creado_en),
        // transporte 4x4
        ocupaTransporte: !!r.ocupa_transporte,
        transporteEstado: r.estado_transporte || '',
        transporteCon: (porId.proveedores[r.proveedor_transporte_id]
                        ? idDe(porId.proveedores[r.proveedor_transporte_id]) : null),
        transporteMonto: r.monto_transporte === null ? 0 : Number(r.monto_transporte),
        // limpieza
        limpiezaHecha: !!r.limpieza_hecha, limpiezaPor: r.limpieza_por || '',
        limpiezaEn: r.limpieza_en ? String(r.limpieza_en).slice(0, 10) : null,
        limpiezaRapida: !!r.limpieza_rapida, diasLimpiar: r.dias_limpiar,
        // Checklist: sólo las tareas que la base creó para ESTA reservación y
        // que siguen aplicando. Una cabaña sin 4x4 no trae la tarea del 4x4.
        checklist: checklistCatalogo.map(c => {
          const m = marcas[c.id];
          if (!m || m.no_aplica) return null;
          return { id: c.id, momento: c.momento, tarea: c.tarea, critica: c.critica,
                   hecho: !!m.hecho, por: m.hecho_por || '',
                   cuando: m.hecho_en ? String(m.hecho_en).slice(0, 10) : null };
        }).filter(Boolean),
        gastos: (gastosPorReserva[r.id] || []).map(g => ({
          id: hijo(g), concepto: g.concepto, monto: Number(g.monto || 0), fecha: g.fecha,
          proveedorId: (porId.proveedores[g.proveedor_id] ? idDe(porId.proveedores[g.proveedor_id]) : null),
          pagado: !!g.pagado, pagadoEn: g.pagado_en }))
      };
    });

    // Cada lead que reservó apunta a su reservación real (el mismo objeto, no
    // una copia): así lo que se cambie desde el lead se guarda de verdad.
    reservas.forEach(r => {
      if (!r.leadId || r.estado === 'cancelada') return;
      const l = leads.find(x => x.id === r.leadId);
      if (l) l.reserva = r;
    });

    const agenda = t.agenda_actividades.map(a => ({
      id: idDe(a), fecha: a.fecha, hora: (a.hora || '').slice(0, 5),
      actividadId: (porId.servicios[a.servicio_id] ? idDe(porId.servicios[a.servicio_id]) : null),
      nombre: a.nombre, personas: a.personas || 1, para: a.para || '', nota: a.nota || '' }));

    const publicaciones = t.publicaciones.map(p => ({
      id: idDe(p), fecha: p.fecha, tipo: p.tipo || 'Post', tema: p.tema, canal: p.canal || '',
      estado: p.estado || 'pendiente', liga: p.liga || '',
      eventoId: (porId.eventos[p.evento_id] ? idDe(porId.eventos[p.evento_id]) : null) }));

    const cotizaciones = t.cotizaciones.map(c => ({
      id: idDe(c), fecha: fechaLocal(c.creada_en),
      leadId: (porId.leads[c.lead_id] ? idDe(porId.leads[c.lead_id]) : null),
      cabana: (porId.cabanas[c.cabana_id] ? idDe(porId.cabanas[c.cabana_id]) : null),
      llegada: c.llegada, salida: c.salida, personas: c.personas,
      total: Number(c.total || 0), anticipo: Number(c.anticipo || 0), mensaje: c.mensaje || '' }));

    const rutina = { diario: [], 0: [], 1: [], 2: [], 3: [], 4: [], 5: [], 6: [] };
    t.rutina_tareas.filter(r => r.activa !== false)
      .sort((a, b) => (a.orden || 0) - (b.orden || 0))
      .forEach(r => { (r.dia === null || r.dia === undefined ? rutina.diario : rutina[r.dia])
                        .push({ id: idDe(r), tarea: r.tarea }); });

    const dias = {}, tareas = {};
    t.plan_dia.forEach(p => {
      const f = String(p.fecha).slice(0, 10);
      if (f === DIA_TAREAS) {
        let x = {}; try { x = JSON.parse(p.evidencia_texto || '{}') || {}; } catch (e) { x = {}; }
        if (Array.isArray(p.evidencia_archivos) && p.evidencia_archivos.length) x.ev = p.evidencia_archivos;
        tareas[p.clave] = x; return;
      }
      (dias[f] = dias[f] || { items: {} }).items[p.clave] = {
        hecho: !!p.hecho, hora: horaDe(p.hecho_en), por: p.hecho_por || '',
        evidencia: (p.evidencia_texto || p.evidencia_url ||
                    (Array.isArray(p.evidencia_archivos) && p.evidencia_archivos.length))
          ? { texto: p.evidencia_texto || '', url: p.evidencia_url || '',
              archivos: Array.isArray(p.evidencia_archivos) ? p.evidencia_archivos : [] } : null };
    });

    const PERMISOS = ['leads', 'reservas', 'dinero', 'eventos', 'metas', 'embudos', 'catalogos', 'borrar'];
    const equipo = (t.equipo || []).map(x => {
      const o = { correo: x.correo, nombre: x.nombre || '', es_dueno: !!x.es_dueno, activo: x.activo !== false };
      PERMISOS.forEach(k => { o[k] = !!x[k]; });
      return o;
    }).sort((a, b) => (b.es_dueno - a.es_dueno) || a.correo.localeCompare(b.correo));

    // Lo que puede hacer quien está usando el panel ahora.
    yo = equipo.find(x => x.correo === String(correoUsuario || '').toLowerCase()) || null;

    // Respuestas rápidas de WhatsApp. Si nunca se han guardado, se arranca con
    // las preguntas que de verdad llegan sobre hospedaje en El Cielo.
    let faq = ajuste('preguntas_frecuentes', null);
    if (!Array.isArray(faq) || !faq.length) faq = FAQ_INICIAL();

    // Historial de cambios. Solo se lee, nunca se escribe desde aquí: lo
    // escriben los disparadores de la base. Se traen los últimos 400 para que
    // la pantalla abra rápido aunque el historial crezca mucho.
    let historial = [];
    try {
      const r = await cliente().from('auditoria').select('*')
        .order('cuando', { ascending: false }).limit(400);
      if (!r.error) historial = (r.data || []).map(movimiento);
    } catch (e) { historial = []; }

    // Fotos y PDFs de cada cabaña. El archivo en sí vive en el cajón de Storage
    // del propio Supabase; aquí solo se guarda dónde quedó y de qué cabaña es.
    const archivos = (t.archivos || []).map(a => ({
      id: a.id, clave: idDe(a),
      cabana: porId.cabanas[a.cabana_id] ? idDe(porId.cabanas[a.cabana_id]) : null,
      evento: porId.eventos[a.evento_id] ? idDe(porId.eventos[a.evento_id]) : null,
      nombre: a.nombre || 'archivo', ruta: a.ruta, tipo: a.tipo || 'otro',
      tamano: Number(a.tamano || 0), descripcion: a.descripcion || '',
      orden: a.orden || 0, subidoPor: a.subido_por || '', subidoEn: a.subido_en,
      contenido: a.contenido_id || null, cajon: a.cajon || CAJON,
      url: urlPublica(a.ruta, a.cajon)
    })).sort((x, y) => (x.orden - y.orden) ||
                       String(x.subidoEn || '').localeCompare(String(y.subidoEn || '')));

    const cont = ajuste('contadores', {}) || {};
    // Avisos escritos a mano que corren en la franja de arriba del panel.
    const avisos = (ajuste('avisos_franja', []) || []).map(x =>
      typeof x === 'string' ? { texto: x, hasta: null } : { texto: String(x.texto || ''), hasta: x.hasta || null })
      .filter(x => x.texto);
    // Las entradas del blog, de la m\u00e1s nueva a la m\u00e1s vieja.
    const blog = (t.blog_entradas || []).map(x => ({
      id: idDe(x), liga: x.liga || '', titulo: x.titulo || '', resumen: x.resumen || '',
      cuerpo: x.cuerpo || '', foto: x.foto || '',
      etiquetas: Array.isArray(x.etiquetas) ? x.etiquetas : [],
      estado: x.estado || 'borrador', publicadaEn: x.publicada_en || null,
      autor: x.autor || '', vistas: Number(x.vistas || 0),
      creada: String(x.creada || '').slice(0, 10)
    })).sort((a, b) => String(b.publicadaEn || b.creada || '')
                        .localeCompare(String(a.publicadaEn || a.creada || '')));

    // Las fotos de El Cielo que ve el hu\u00e9sped en su portal.
    const fotos = (ajuste('fotos_carrusel', []) || []).map(x =>
      typeof x === 'string' ? { archivo: x, pie: '' }
                            : { archivo: String(x.archivo || ''), pie: String(x.pie || '') })
      .filter(x => x.archivo);

    // Lo que cuesta cada cosa (pestaña Dinero). Sin permiso de dinero no se carga.
    const veDinero = !!(yo && yo.activo && (yo.es_dueno || yo.dinero));
    const fz = veDinero ? ajuste('finanzas', null) : null;
    const finanzas = fz && typeof fz === 'object' && !Array.isArray(fz) ? {
      reglas: Array.isArray(fz.reglas) ? fz.reglas : [], fijos: Array.isArray(fz.fijos) ? fz.fijos : [],
      duenos: fz.duenos || {}, tours: fz.tours || {}, esperadas: fz.esperadas || {},
      reparto: fz.reparto === 'ingreso' ? 'ingreso' : 'igual' } : null;
    // 1-ene-2027, reglas del dueño: la comisión de quien vende es sobre la utilidad (10 %) y el
    // 4x4 se vende en 3,000 y cuesta 2,500. Solo llena lo que falta: lo ya capturado se respeta.
    if (finanzas) finanzas.reglas.forEach(x => {
      const ene = '2027-01', hay = Object.keys(x.meses || {}).length > 0;
      if (x.id === 'venta' && !x.tipos && (x.tipo === 'pct' || !hay)) {
        x.tipos = { [ene]: 'utilidad' }; if (!hay) x.meses = { [ene]: 10 };
      }
      if (x.id === 'transporte' && !x.venta) {
        x.venta = { [ene]: 3000 }; if (!hay) x.meses = { [ene]: 2500 };
      }
    });
    if (!veDinero) historial = historial.filter(x => !(x.tabla === 'ajustes' && x.registro === 'finanzas'));

    const S = { finanzas: finanzas, avisos: avisos, blog: blog, fotos: fotos,
                fotosBase: ajuste('fotos_base', CONFIG.sitio + '/fotos/'),
                recordatorios: (function () {
                  const v = ajuste('recordatorios_texto', null);
                  return (v && typeof v === 'object' && !Array.isArray(v)) ? v : {};
                })(),
                recordatoriosHechos: (function () {
                  const v = ajuste('recordatorios_enviados', null);
                  return Array.isArray(v) ? v.map(String) : [];
                })(),
                equipo: equipo, proveedores: proveedores, checklistCatalogo: checklistCatalogo,
                leads: leads, eventos: eventos, metas: metas, embudos: embudos, catalogo: catalogo,
                bloqueos: bloqueos, reservas: reservas, agenda: agenda, rutina: rutina, dias: dias, tareas: tareas,
                motor: (function () { const v = ajuste('motor_reglas', null);
                  return v && typeof v === 'object' && !Array.isArray(v) ? v : null; })(),
                publicaciones: publicaciones, cotizaciones: cotizaciones, faq: faq,
                incidencias: incidencias, historial: historial, archivos: archivos,
                contenidos: contenidos && contenidos.map(contenidoDe)
                  .sort((a, b) => (a.orden - b.orden) || (a.id - b.id)),
                // Los servicios tal cual vienen de la base. El catálogo de arriba
                // está pensado para el cotizador; esto es para el editor del
                // portal, que necesita el id real y los campos nuevos.
                serviciosCrudos: (t.servicios || []).map(x => ({
                  id: x.id, clave: idDe(x), nombre: x.nombre, tipo: x.tipo,
                  descripcion: x.descripcion || '', duracion: x.duracion || '',
                  zona: x.zona || '', mostrar_portal: !!x.mostrar_portal,
                  activo: x.activo !== false,
                  precio: Number(x.precio || 0), cobro: x.cobro || 'persona',
                  capacidadMin: x.capacidad_min, capacidadMax: x.capacidad_max,
                  foto: x.foto_ruta || '' })),
                sig: cont.sig || leads.length + 1, sigE: cont.sigE || eventos.length + 1,
                sigM: cont.sigM || metas.length + 1, sigX: cont.sigX || 100 };

    // Instantánea inicial: a partir de aquí, guardar solo manda lo que cambie.
    foto = {};
    MAPA.forEach(spec => {
      const m = {};
      spec.filas(S).forEach(x => { m[x.clave] = firma(Object.assign({}, x.fila, x.extra || {})); });
      foto[spec.tabla] = m;
    });
    return S;
  }

  /* =========================================================================
     Acceso
     ========================================================================= */
  async function sesion() {
    const { data } = await cliente().auth.getSession();
    const s = data && data.session;
    correoUsuario = s && s.user ? s.user.email : null;
    return s || null;
  }

  async function entrar(correo, contrasena) {
    const { data, error } = await cliente().auth.signInWithPassword({
      email: String(correo || '').trim(), password: String(contrasena || '')
    });
    if (error) {
      const m = String(error.message || '');
      if (/Invalid login credentials/i.test(m)) throw new Error('El correo o la contraseña no coinciden.');
      if (/Email not confirmed/i.test(m)) throw new Error('Esa cuenta todavía no está confirmada.');
      throw new Error(m || 'No se pudo entrar.');
    }
    correoUsuario = data.user.email;
    return data.user;
  }

  async function salir() {
    await cliente().auth.signOut();
    correoUsuario = null; yo = null; foto = {}; ids = {};
  }

  async function cambiarContrasena(nueva) {
    const { error } = await cliente().auth.updateUser({ password: String(nueva) });
    if (error) throw new Error(error.message);
  }

  // Nombre corto para firmar lo que se hace: lo que va antes de la arroba.
  function usuario() {
    if (!correoUsuario) return 'equipo';
    const n = correoUsuario.split('@')[0];
    return n.length > 18 ? n.slice(0, 18) : n;
  }

  /* =========================================================================
     Fotos y archivos de las cabañas
     -------------------------------------------------------------------------
     Los archivos viven en el cajón "cabanas" del propio Supabase. Ese cajón es
     PÚBLICO a propósito: así el link se puede pegar en WhatsApp y el cliente lo
     abre sin cuenta ni contraseña. Por lo mismo, aquí van fotos de las cabañas
     y documentos para clientes, NUNCA identificaciones ni comprobantes de pago.

     Estos archivos no pasan por el guardado por diferencias: subir y borrar se
     hace al momento, porque un archivo es grande y no se puede ir comparando
     cada medio segundo como se hace con los leads.
     ========================================================================= */
  const CAJON = 'cabanas';
  const LIMITE_ARCHIVO = 25 * 1024 * 1024;         // 25 MB
  const TIPOS_ARCHIVO = ['image/jpeg', 'image/jpg', 'image/png', 'image/webp',
                         'image/heic', 'image/heif', 'image/gif', 'application/pdf'];

  function urlPublica(ruta, cajon) {
    if (!ruta) return '';
    const base = String((window.CONFIG || {}).url || '').replace(/\/+$/, '');
    return base + '/storage/v1/object/public/' + (cajon || CAJON) + '/' +
           String(ruta).split('/').map(encodeURIComponent).join('/');
  }

  // Deja el nombre en algo que ningún servidor rechace: sin acentos, sin
  // espacios y sin signos raros. El nombre bonito se guarda aparte, en la fila.
  function nombreSeguro(n) {
    const limpio = String(n || 'archivo')
      .normalize('NFD').replace(/[̀-ͯ]/g, '')
      .replace(/[^a-zA-Z0-9.\-_]+/g, '-')
      .replace(/-+/g, '-').replace(/^[-.]+|-+$/g, '');
    return (limpio.slice(-60) || 'archivo');
  }

  function tipoDe(mime, nombre) {
    const m = String(mime || '').toLowerCase();
    if (m === 'application/pdf' || /\.pdf$/i.test(nombre || '')) return 'pdf';
    if (m.indexOf('image/') === 0 || /\.(jpe?g|png|webp|heic|heif|gif)$/i.test(nombre || '')) return 'foto';
    return 'otro';
  }

  async function subirArchivo(file, destino) {
    const c = cliente();
    destino = destino || {};
    if (!file) throw new Error('No se escogió ningún archivo.');
    if (file.size > LIMITE_ARCHIVO)
      throw new Error('"' + file.name + '" pesa ' + (file.size / 1048576).toFixed(1) +
                      ' MB y el máximo son 25 MB. Si es una foto, mándala en calidad normal.');
    const mime = String(file.type || '').toLowerCase();
    const tipo = tipoDe(mime, file.name);
    if (tipo === 'otro')
      throw new Error('"' + file.name + '" no se puede subir. Solo fotos (JPG, PNG, WEBP, HEIC) y PDF.');

    let cabId = null, evId = null;
    if (destino.cabana) {
      cabId = ref('cabanas', destino.cabana);
      if (cabId === null)
        throw new Error('Esa cabaña todavía no termina de guardarse. Espera a que arriba diga ' +
                        '"Todo guardado" y vuelve a intentar.');
    }
    if (destino.evento) evId = ref('eventos', destino.evento);

    const carpeta = cabId ? 'cabana-' + cabId : (evId ? 'evento-' + evId : 'general');
    const sello = Date.now() + '-' + Math.random().toString(36).slice(2, 7);
    const ruta = carpeta + '/' + sello + '-' + nombreSeguro(file.name);

    // Una hora de caché: suficiente para que WhatsApp arme la vista previa rápido,
    // y poco para que un archivo borrado deje de abrirse pronto.
    const sub = await c.storage.from(CAJON).upload(ruta, file, {
      cacheControl: '3600', upsert: false,
      contentType: file.type || (tipo === 'pdf' ? 'application/pdf' : undefined) });
    if (sub.error) {
      const m = String(sub.error.message || '');
      if (sinPermiso(sub.error) || /policy|unauthorized|403/i.test(m))
        throw new Error('No tienes permiso para subir archivos. Pídele al dueño que te marque ' +
                        '"Editar precios" en Ajustes → Equipo.');
      if (/bucket.*not found/i.test(m))
        throw new Error('Falta crear el cajón de archivos en Supabase (migración 009).');
      throw new Error('No se pudo subir "' + file.name + '": ' + m);
    }

    const fila = {
      clave: 'ar' + sello,
      cabana_id: cabId, evento_id: evId,
      nombre: String(file.name || 'archivo').slice(0, 120),
      ruta: ruta, tipo: tipo, tamano: file.size,
      orden: Number(destino.orden) || 0,
      subido_por: correoUsuario || null
    };
    const ins = await c.from('archivos').insert(fila).select().single();
    if (ins.error) {
      // Si no se pudo anotar en la libreta, se quita el archivo para que no
      // quede ocupando espacio sin que nadie sepa que está ahí.
      try { await c.storage.from(CAJON).remove([ruta]); } catch (e) { /* ya qué */ }
      if (sinPermiso(ins.error))
        throw new Error('No tienes permiso para subir archivos. Pídele al dueño que te marque ' +
                        '"Editar precios" en Ajustes → Equipo.');
      throw new Error('No se pudo guardar "' + file.name + '": ' + ins.error.message);
    }
    const a = ins.data;
    return { id: a.id, clave: a.clave, cabana: destino.cabana || null, evento: destino.evento || null,
             nombre: a.nombre, ruta: a.ruta, tipo: a.tipo, tamano: Number(a.tamano || 0),
             descripcion: a.descripcion || '', orden: a.orden || 0,
             subidoPor: a.subido_por || '', subidoEn: a.subido_en, url: urlPublica(a.ruta) };
  }

  async function borrarArchivo(a) {
    const c = cliente();
    const del = await c.from('archivos').delete().eq('id', a.id);
    if (del.error) {
      if (sinPermiso(del.error))
        throw new Error('No tienes permiso para borrar archivos. Pídele al dueño que te marque ' +
                        '"Borrar" en Ajustes → Equipo.');
      throw new Error('No se pudo borrar: ' + del.error.message);
    }
    // Si esto falla, el archivo queda en el cajón pero ya no aparece en ningún
    // lado. Es preferible a dejar la fila apuntando a un archivo que ya no está.
    try { await c.storage.from(a.cajon || CAJON).remove([a.ruta]); } catch (e) { /* no pasa nada */ }
  }

  /* =========================================================================
     Biblioteca de contenidos (migración 029)
     -------------------------------------------------------------------------
     Se guarda al momento, igual que los archivos. Los videos y las fotos van
     al cajón "contenidos", que es público como el de las cabañas.
     ========================================================================= */
  const CAJON_CONTENIDOS = 'contenidos';
  const LIMITE_VIDEO = 50 * 1024 * 1024;           // lo máximo del plan gratis de Supabase
  const MIME_CONTENIDO = { mp4: 'video/mp4', m4v: 'video/mp4', mov: 'video/quicktime',
    webm: 'video/webm', '3gp': 'video/3gpp', jpg: 'image/jpeg', jpeg: 'image/jpeg',
    png: 'image/png', webp: 'image/webp', gif: 'image/gif' };

  function contenidoDe(x) {
    return { id: x.id, tema: x.tema, titulo: x.titulo || '', mensaje: x.mensaje || '',
             enlace: x.enlace || '', orden: x.orden || 0 };
  }

  async function guardarContenido(id, campos) {
    const c = cliente();
    const fila = { tema: campos.tema, titulo: campos.titulo, mensaje: campos.mensaje,
                   enlace: txt(campos.enlace) };
    if (!id) { fila.creado_por = correoUsuario || null; fila.orden = 100; }
    const { data, error } = await (id
      ? c.from('contenidos').update(fila).eq('id', id)
      : c.from('contenidos').insert(fila)).select().single();
    if (error) {
      // Sin permiso, la base no marca error al cambiar: contesta con cero filas.
      if (sinPermiso(error) || error.code === 'PGRST116')
        throw new Error('No tienes permiso para cambiar la biblioteca. Pídele al dueño que te ' +
                        'marque "Leads" en Ajustes → Equipo.');
      throw new Error('No se pudo guardar el contenido: ' + error.message);
    }
    return contenidoDe(data);
  }

  async function borrarContenido(id, archivos) {
    const c = cliente();
    const { data, error } = await c.from('contenidos').delete().eq('id', id).select('id');
    if (error && !sinPermiso(error)) throw new Error('No se pudo borrar: ' + error.message);
    if (error || !data || !data.length)
      throw new Error('No tienes permiso para borrar contenidos. Pídele al dueño que te marque ' +
                      '"Borrar" en Ajustes → Equipo.');
    const rutas = (archivos || []).map(a => a.ruta);
    if (rutas.length) {
      try { await c.storage.from(CAJON_CONTENIDOS).remove(rutas); } catch (e) { /* no pasa nada */ }
    }
  }

  // Sube con XMLHttpRequest porque es lo único que avisa cuánto lleva: un video
  // tarda, y sin porcentaje parece que se trabó.
  async function subirDeContenido(file, contenidoId, avance) {
    const c = cliente();
    const ext = (String(file.name || '').match(/\.([a-z0-9]+)$/i) || ['', ''])[1].toLowerCase();
    const mime = MIME_CONTENIDO[ext] || String(file.type || '').toLowerCase();
    if (Object.keys(MIME_CONTENIDO).every(k => MIME_CONTENIDO[k] !== mime))
      throw new Error('"' + file.name + '" no se puede subir. Solo videos (MP4, MOV, WEBM) y ' +
                      'fotos (JPG, PNG, WEBP).');
    if (file.size > LIMITE_VIDEO)
      throw new Error('"' + file.name + '" pesa ' + (file.size / 1048576).toFixed(0) +
                      ' MB y el máximo son 50 MB. Recórtalo o grábalo en 720p; si es largo, ' +
                      'súbelo a YouTube o Instagram y pega el enlace en el contenido.');
    const ses = await c.auth.getSession();
    const token = ses.data && ses.data.session && ses.data.session.access_token;
    if (!token) throw new Error('Tu sesión se cerró. Vuelve a entrar al panel.');

    const sello = Date.now() + '-' + Math.random().toString(36).slice(2, 7);
    const ruta = 'contenido-' + contenidoId + '/' + sello + '-' + nombreSeguro(file.name);
    await new Promise((bien, mal) => {
      const x = new XMLHttpRequest();
      x.open('POST', String(window.CONFIG.url).replace(/\/+$/, '') + '/storage/v1/object/' +
                     CAJON_CONTENIDOS + '/' + ruta);
      x.setRequestHeader('Authorization', 'Bearer ' + token);
      x.setRequestHeader('apikey', window.CONFIG.key);
      x.setRequestHeader('Content-Type', mime);
      x.setRequestHeader('Cache-Control', 'max-age=3600');
      x.upload.onprogress = e => { if (e.lengthComputable && avance) avance(Math.round(e.loaded / e.total * 100)); };
      x.onerror = () => mal(new Error('Se cortó el internet al subir "' + file.name + '". Inténtalo otra vez.'));
      x.onload = () => {
        if (x.status >= 200 && x.status < 300) return bien();
        let m = ''; try { m = JSON.parse(x.responseText).message || ''; } catch (e) { m = x.responseText; }
        mal(new Error(
          /bucket.*not found/i.test(m) ? 'Falta crear el cajón de videos en Supabase (migración 029).'
          : /policy|unauthorized/i.test(m) ? 'No tienes permiso para subir videos. Pídele al dueño que te marque "Leads" en Ajustes → Equipo.'
          : 'No se pudo subir "' + file.name + '": ' + (m || 'error ' + x.status)));
      };
      x.send(file);
    });

    const ins = await c.from('archivos').insert({
      clave: 'ar' + sello, contenido_id: contenidoId, cajon: CAJON_CONTENIDOS,
      nombre: String(file.name || 'archivo').slice(0, 120), ruta: ruta,
      tipo: mime.indexOf('video/') === 0 ? 'video' : 'foto', tamano: file.size,
      subido_por: correoUsuario || null
    }).select().single();
    if (ins.error) {
      try { await c.storage.from(CAJON_CONTENIDOS).remove([ruta]); } catch (e) { /* ya qué */ }
      throw new Error('No se pudo guardar "' + file.name + '": ' + ins.error.message);
    }
    const a = ins.data;
    return { id: a.id, clave: a.clave, cabana: null, evento: null, contenido: a.contenido_id,
             cajon: a.cajon, nombre: a.nombre, ruta: a.ruta, tipo: a.tipo,
             tamano: Number(a.tamano || 0), descripcion: '', orden: 0,
             subidoPor: a.subido_por || '', subidoEn: a.subido_en, url: urlPublica(a.ruta, a.cajon) };
  }

  async function actualizarArchivo(id, campos) {
    const c = cliente();
    const { error } = await c.from('archivos').update(campos).eq('id', id);
    if (error) {
      if (sinPermiso(error))
        throw new Error('No tienes permiso para cambiar archivos.');
      throw new Error(error.message);
    }
  }

  /* =========================================================================
     Pagos del portal: bandeja, validación y enlaces
     -------------------------------------------------------------------------
     Nada de esto pasa por el guardado por diferencias. Son acciones puntuales
     que la base ejecuta con sus propias reglas: quién puede validar, qué no se
     puede borrar, y cómo se evita duplicar un movimiento.
     ========================================================================= */

  // Lo que el huésped reportó y nadie ha confirmado todavía.
  async function comprobantesPendientes() {
    const { data, error } = await cliente()
      .from('v_comprobantes_pendientes').select('*');
    if (error) { if (sinPermiso(error)) return []; throw new Error(error.message); }
    return (data || []).map(x => ({
      id: x.id, reservaId: x.reservacion_id, folio: x.folio, cliente: x.cliente,
      celular: x.celular, cabana: x.cabana, llegada: x.fecha_llegada,
      monto: Number(x.monto || 0), fecha: x.fecha_transferencia,
      metodo: x.metodo, referencia: x.referencia,
      ruta: x.comprobante_ruta, tipoArchivo: x.comprobante_tipo,
      nota: x.nota, subidoPor: x.subido_por, creado: x.creado_en,
      horas: x.horas_esperando, saldo: Number(x.saldo_actual || 0),
      duplicado: !!x.posible_duplicado
    }));
  }

  // El dinero de una reservación, calculado por el servidor.
  async function dineroDe(reservaId) {
    const { data, error } = await cliente().rpc('dinero_reserva', { p_reserva: reservaId });
    if (error) throw new Error(error.message);
    return data;
  }

  async function validarPago(id, nota) {
    const { data, error } = await cliente().rpc('validar_pago', { p_pago: id, p_nota: nota || null });
    if (error) throw new Error(mensajeClaro(error));
    if (data && data.error) throw new Error(data.mensaje || data.error);
    return data;
  }

  async function rechazarPago(id, motivo) {
    const { data, error } = await cliente().rpc('rechazar_pago', { p_pago: id, p_motivo: motivo });
    if (error) throw new Error(mensajeClaro(error));
    if (data && data.error) throw new Error(data.mensaje || data.error);
    return data;
  }

  async function registrarPago(reservaId, datos) {
    const { data, error } = await cliente().rpc('registrar_pago_manual', {
      p_reserva: reservaId, p_monto: datos.monto, p_fecha: datos.fecha || null,
      p_metodo: datos.metodo || 'efectivo', p_tipo: datos.tipo || 'anticipo',
      p_referencia: datos.referencia || null, p_nota: datos.nota || null,
      p_idem: datos.idem || null });
    if (error) throw new Error(mensajeClaro(error));
    return data;
  }

  /* =========================================================================
     Resumen diario del equipo
     -------------------------------------------------------------------------
     Lo escribe sola la base todos los días a las 7:30 de la mañana. Aquí sólo
     se lee. Si todavía no existe el de hoy (por ejemplo si abres el panel a
     las 6 a.m.), se pide que lo arme en ese momento.
     ========================================================================= */
  async function avisoDelDia() {
    const c = cliente();
    const hoy = new Date(Date.now() - new Date().getTimezoneOffset() * 60000)
                  .toISOString().slice(0, 10);
    let { data, error } = await c.from('avisos_equipo').select('*').eq('fecha', hoy).maybeSingle();
    if (error && !sinPermiso(error)) throw new Error(mensajeClaro(error));
    if (!data) {
      const r = await c.rpc('generar_avisos_equipo');
      if (r.error) { if (sinPermiso(r.error)) return null; throw new Error(mensajeClaro(r.error)); }
      data = r.data;
    }
    return data || null;
  }

  async function marcarAvisoEnviado(fecha, quien) {
    const { error } = await cliente().from('avisos_equipo')
      .update({ enviado: true, enviado_en: new Date().toISOString(), enviado_por: quien || null })
      .eq('fecha', fecha);
    if (error) throw new Error(mensajeClaro(error));
  }

  const ES_UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

  // Después de cambiar algo que mueve las tareas (el 4x4, la cabaña), la base
  // recalcula cuáles aplican. Esto vuelve a leer sólo esa reservación, para
  // que la pantalla lo refleje sin recargar todo el panel.
  async function refrescarChecklist(reservaId) {
    const real = ref('reservaciones', reservaId) ||
                 (ES_UUID.test(String(reservaId)) ? String(reservaId) : null);
    if (!real) return null;
    const c = cliente();
    const r = await c.rpc('recalcular_checklist', { p_reserva: real });
    if (r.error && !sinPermiso(r.error)) throw new Error(mensajeClaro(r.error));
    const { data, error } = await c.from('checklist_reserva').select('*').eq('reservacion_id', real);
    if (error) throw new Error(mensajeClaro(error));
    return data || [];
  }

  // Un enlace nuevo para el huésped. Se guarda en la base con vencimiento.
  async function enlaceDePago(reservaId, dias) {
    // El panel trabaja con su propia clave; la base necesita el id de verdad.
    // Las reservaciones viejas traen clave = id, las nuevas no.
    const real = ref('reservaciones', reservaId) ||
                 (ES_UUID.test(String(reservaId)) ? String(reservaId) : null);
    if (!real) throw new Error('Esa reservaci\u00f3n todav\u00eda no termina de guardarse. Espera unos segundos y vuelve a intentar.');
    const { data, error } = await cliente().rpc('nuevo_token_acceso', {
      p_reserva: real, p_tipo: 'huesped',
      p_dias: dias === undefined ? 180 : dias });
    if (error) throw new Error(mensajeClaro(error));
    const base = String((window.CONFIG || {}).portal || '').replace(/\/+$/, '');
    return (base || (location.origin + '/portal')) + '/pago.html?t=' + encodeURIComponent(data);
  }

  // Ver el comprobante: el cajón es privado, así que se pide una liga temporal.
  // --- Evidencias del Plan del día -----------------------------------------
  // Van a su propio cajón, PRIVADO: una evidencia puede ser la foto de una
  // identificación. Se guarda la ruta, no una dirección pública, y para verla
  // se pide un enlace que caduca.
  const TIPOS_EVIDENCIA = {
    'application/pdf': 'pdf',
    'application/msword': 'word',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document': 'word',
    'application/vnd.ms-excel': 'excel',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet': 'excel',
    'text/plain': 'texto', 'text/csv': 'texto'
  };
  function tipoEvidencia(mime, nombre) {
    const m = String(mime || '').toLowerCase();
    if (m.indexOf('image/') === 0) return 'foto';
    if (TIPOS_EVIDENCIA[m]) return TIPOS_EVIDENCIA[m];
    const n = String(nombre || '').toLowerCase();
    if (/\.pdf$/.test(n)) return 'pdf';
    if (/\.(docx?|rtf)$/.test(n)) return 'word';
    if (/\.(xlsx?|csv)$/.test(n)) return 'excel';
    if (/\.(jpe?g|png|webp|heic|heif|gif)$/.test(n)) return 'foto';
    if (/\.txt$/.test(n)) return 'texto';
    return 'otro';
  }

  async function subirEvidencia(file, clave) {
    if (!file) throw new Error('No se escogió ningún archivo.');
    if (file.size > LIMITE_ARCHIVO)
      throw new Error('"' + file.name + '" pesa ' + (file.size / 1048576).toFixed(1) +
                      ' MB y el máximo son 25 MB.');
    const tipo = tipoEvidencia(file.type, file.name);
    if (tipo === 'otro')
      throw new Error('"' + file.name + '" no se puede subir. Se aceptan fotos, PDF, ' +
                      'Word, Excel y archivos de texto.');
    const sello = Date.now() + '-' + Math.random().toString(36).slice(2, 7);
    const ruta = 'plan/' + nombreSeguro(String(clave || 'tarea')) + '/' + sello + '-' + nombreSeguro(file.name);
    const sub = await cliente().storage.from('evidencias').upload(ruta, file, {
      cacheControl: '60', upsert: false, contentType: file.type || undefined });
    if (sub.error) {
      const m = String(sub.error.message || '');
      if (/bucket.*not found/i.test(m))
        throw new Error('Falta crear el cajón de evidencias en Supabase (migración 025).');
      if (/policy|unauthorized|403/i.test(m))
        throw new Error('No tienes permiso para subir evidencias.');
      if (/mime|content.?type/i.test(m))
        throw new Error('Ese tipo de archivo no se acepta. Prueba con foto, PDF, Word o Excel.');
      throw new Error('No se pudo subir "' + file.name + '": ' + m);
    }
    return { nombre: file.name, ruta: ruta, tipo: tipo, tamano: file.size };
  }

  async function verEvidencia(ruta, segundos) {
    const { data, error } = await cliente().storage
      .from('evidencias').createSignedUrl(ruta, segundos || 300);
    if (error) throw new Error('No se pudo abrir el archivo: ' + error.message);
    return data.signedUrl;
  }

  async function borrarEvidencia(ruta) {
    const { error } = await cliente().storage.from('evidencias').remove([ruta]);
    if (error && !/not found/i.test(String(error.message || ''))) {
      throw new Error('No se pudo quitar el archivo: ' + error.message);
    }
  }

  // Un renglón del historial, como lo usa el panel. De las reservaciones se
  // guarda a cuál pertenece, para poder decir de quién era.
  function movimiento(x) {
    const f = x.fila || {}, m = { id: x.id, cuando: x.cuando, quien: x.quien || 'sistema',
      tabla: x.tabla, operacion: x.operacion, registro: x.registro, resumen: x.resumen || '', cambios: x.cambios || null,
      reservaId: x.tabla === 'reservaciones' ? f.id : f.reservacion_id || null, catalogoId: f.catalogo_id || null };
    // Las notas de los recordatorios van en un solo texto: se enseña qué pasó, no el texto crudo.
    if (x.tabla === 'plan_dia' && String(f.fecha || '').slice(0, 10) === DIA_TAREAS) {
      let t = {}; try { t = JSON.parse(f.evidencia_texto || '{}') || {}; } catch (e) { t = {}; }
      const u = (t.hist || [])[(t.hist || []).length - 1];
      m.resumen = (t.t ? t.t + ': ' : '') + (u ? u.a : 'recordatorio'); m.cambios = null; m.recordatorio = String(f.clave || '');
    }
    if (x.tabla === 'ajustes' && x.registro === 'motor_reglas') { m.resumen = 'Recordatorios automáticos'; m.cambios = null; }
    return m;
  }
  async function buscarHistorial(o) {
    let q = cliente().from('auditoria').select('*').order('id', { ascending: false });
    if (o.quien) q = o.quien === 'sistema' ? q.or('quien.is.null,quien.eq.sistema') : q.eq('quien', o.quien);
    if (o.tablas) q = q.in('tabla', o.tablas);
    if (o.desde) q = q.gte('cuando', o.desde);
    if (o.hasta) q = q.lt('cuando', o.hasta);
    if (o.antesDe) q = q.lt('id', o.antesDe);
    const { data, error } = await q.limit(300);
    if (error) throw new Error(mensajeClaro(error));
    return (data || []).map(movimiento);
  }

  // Lo más barato que se puede preguntar: ¿hay algo nuevo en el historial?
  // Una sola fila. Sirve para que el panel se entere de lo que hizo la otra
  // persona sin traerse toda la base cada rato.
  async function ultimoMovimiento() {
    const { data, error } = await cliente().from('auditoria')
      .select('cuando, quien').order('cuando', { ascending: false }).limit(1);
    if (error || !data || !data.length) return null;
    return data[0];
  }

  async function verComprobante(ruta, segundos) {
    const { data, error } = await cliente().storage
      .from('comprobantes').createSignedUrl(ruta, segundos || 300);
    if (error) throw new Error('No se pudo abrir el comprobante: ' + error.message);
    return data.signedUrl;
  }

  // Tours que los huéspedes pidieron desde su portal.
  async function solicitudes() {
    const { data, error } = await cliente().from('v_solicitudes').select('*');
    if (error) { if (sinPermiso(error)) return []; throw new Error(error.message); }
    return (data || []).map(x => ({
      id: x.id, reservaId: x.reservacion_id, folio: x.folio, cliente: x.cliente,
      celular: x.celular || x.celular_reserva, cabana: x.cabana, llegada: x.fecha_llegada,
      servicio: x.nombre_servicio, personas: x.personas, nota: x.nota,
      precio: Number(x.precio || 0), cobro: x.cobro,
      creada: x.creada, horas: x.horas_esperando
    }));
  }

  /* =========================================================================
     Disponibilidad con los propietarios de cabañas de terceros
     ========================================================================= */
  // Crea (o reusa) la pregunta y devuelve el enlace listo para WhatsApp.
  async function pedirDisponibilidad(reservaId, dias, nota) {
    const real = ref('reservaciones', reservaId) ||
                 (ES_UUID.test(String(reservaId)) ? String(reservaId) : null);
    if (!real) throw new Error('Esa reservaci\u00f3n todav\u00eda no termina de guardarse. Espera unos segundos.');
    const { data, error } = await cliente().rpc('pedir_disponibilidad', {
      p_reserva: real, p_dias: dias === undefined ? 7 : dias, p_nota: nota || null });
    if (error) throw new Error(mensajeClaro(error));
    const base = String((window.CONFIG || {}).portal || '').replace(/\/+$/, '');
    return (base || (location.origin + '/portal')) + '/propietario.html?t=' + encodeURIComponent(data);
  }

  async function disponibilidades() {
    const { data, error } = await cliente().from('v_solicitudes_disponibilidad').select('*');
    if (error) { if (sinPermiso(error)) return []; throw new Error(error.message); }
    return (data || []).map(x => ({
      id: x.id, token: x.token, reservaId: x.reservacion_id, estado: x.estado,
      llegada: x.llegada, salida: x.salida, personas: x.personas,
      pago: x.precio_proveedor === null ? null : Number(x.precio_proveedor),
      nota: x.nota_equipo, respuesta: x.respuesta_nota,
      cabana: x.cabana, zona: x.zona, propietario: x.propietario,
      lada: x.lada_pais || '52', celular: x.celular,
      folio: x.folio, huesped: x.huesped,
      creada: x.creada_en, respondida: x.respondida_en, vence: x.vence_en,
      horas: x.horas_esperando === null ? null : Number(x.horas_esperando)
    }));
  }

  // Cancelar la pregunta: el enlace deja de abrir.
  async function cancelarDisponibilidad(id) {
    const { error } = await cliente().from('solicitudes_disponibilidad')
      .update({ revocado: true, estado: 'cancelada' }).eq('id', id);
    if (error) throw new Error(mensajeClaro(error));
  }

  // Lo que el equipo le va a pagar al dueño por esas noches.
  async function pagoAlPropietario(id, monto) {
    const { error } = await cliente().from('solicitudes_disponibilidad')
      .update({ precio_proveedor: monto === '' || monto === null ? null : Number(monto) }).eq('id', id);
    if (error) throw new Error(mensajeClaro(error));
  }

  async function atenderSolicitud(id, estado, respuesta) {
    const { data, error } = await cliente().rpc('atender_solicitud', {
      p_id: id, p_estado: estado, p_respuesta: respuesta || null });
    if (error) throw new Error(mensajeClaro(error));
    return data;
  }

  // Las políticas de la casa, para leerlas y editarlas desde Ajustes.
  async function politicas() {
    const { data, error } = await cliente().from('politicas').select('*').order('orden');
    if (error) { if (sinPermiso(error)) return []; throw new Error(error.message); }
    return data || [];
  }

  async function guardarPolitica(id, campos) {
    const { error } = await cliente().from('politicas')
      .update(Object.assign({}, campos, { actualizada: new Date().toISOString(),
                                          actualizada_por: correoUsuario })).eq('id', id);
    if (error) throw new Error(mensajeClaro(error));
  }

  // Una condición nueva, en blanco, lista para escribirle encima.
  async function crearPolitica() {
    const { data, error } = await cliente().from('politicas')
      .insert({ titulo: 'Condici\u00f3n nueva', texto: '', activa: false,
                obligatoria: false, orden: 99, actualizada_por: correoUsuario })
      .select().single();
    if (error) throw new Error(mensajeClaro(error));
    return data;
  }

  // Las condiciones que el huésped ya aceptó quedan guardadas con su texto
  // completo en 'aceptaciones', así que borrar una de aquí no borra la
  // prueba de lo que alguien aceptó en su momento.
  async function borrarPolitica(id) {
    const { error } = await cliente().from('politicas').delete().eq('id', id);
    if (error) throw new Error(mensajeClaro(error));
  }

  // Una experiencia nueva. Vive en 'servicios', igual que las de Precios.
  async function crearExperiencia(tipo) {
    const { data, error } = await cliente().from('servicios')
      .insert({ nombre: 'Experiencia nueva', tipo: tipo === 'transporte' ? 'transporte' : 'actividad',
                precio: 0, cobro: 'persona', activo: true, mostrar_portal: false })
      .select().single();
    if (error) throw new Error(mensajeClaro(error));
    return data;
  }

  // Borrar una experiencia. La base lo impide si está metida en una cotización
  // o en la agenda, y con razón: borrarla dejaría cuentas sin explicación. En
  // ese caso se avisa qué hacer en lugar de soltar un error de programador.
  async function borrarExperiencia(id) {
    const c = cliente();
    const [cot, ag] = await Promise.all([
      c.from('cotizacion_servicios').select('servicio_id', { count: 'exact', head: true }).eq('servicio_id', id),
      c.from('agenda_actividades').select('servicio_id', { count: 'exact', head: true }).eq('servicio_id', id)
    ]);
    const usos = (cot.count || 0) + (ag.count || 0);
    if (usos > 0) {
      throw new Error('No se puede borrar: está usada en ' + usos +
        (usos === 1 ? ' cotización o actividad ya guardada' : ' cotizaciones o actividades ya guardadas') +
        '. Mejor quítale la palomita de "Mostrar en el portal": deja de ofrecerse y no se pierde el historial.');
    }
    const { error } = await c.from('servicios').delete().eq('id', id);
    if (error) throw new Error(mensajeClaro(error));
  }

  // Qué experiencias se le muestran al huésped, y con qué texto.
  async function guardarExperiencia(id, campos) {
    const { error } = await cliente().from('servicios').update(campos).eq('id', id);
    if (error) throw new Error(mensajeClaro(error));
  }

  // Quién aceptó las condiciones, y cuándo. Solo lectura: no se puede alterar.
  async function aceptacionesDe(reservaId) {
    const { data, error } = await cliente().from('aceptaciones')
      .select('nombre_escrito, cuando, texto').eq('reservacion_id', reservaId)
      .order('cuando', { ascending: false });
    if (error) return [];
    return data || [];
  }

  function mensajeClaro(error) {
    const m = String((error && error.message) || '');
    if (/permiso/i.test(m)) return m;
    if (sinPermiso(error)) return 'No tienes permiso para hacer eso.';
    return m || 'No se pudo completar la operación.';
  }

  /* =========================================================================
     Interfaz pública
     ========================================================================= */
  return {
    sesion: sesion,
    entrar: entrar,
    salir: salir,
    cambiarContrasena: cambiarContrasena,
    usuario: usuario,
    correo: () => correoUsuario,
    // Qué puede hacer quien entró. Ojo: esto sirve para ACOMODAR LA PANTALLA.
    // La seguridad de verdad la aplica la base de datos, no estas funciones.
    yo: () => yo,
    soyDueno: () => !!(yo && yo.es_dueno),
    puedo: p => !!(yo && yo.activo && (yo.es_dueno || yo[p])),
    PERMISOS: ['leads', 'reservas', 'dinero', 'eventos', 'metas', 'embudos', 'catalogos', 'borrar'],
    leerTodo: leerTodo,
    guardar: guardar,
    // Para la pantalla de revisión y para depurar.
    cliente: cliente,
    tablas: () => MAPA.map(m => m.tabla),
    // Pagos del portal: acciones directas, con las reglas de la base.
    comprobantesPendientes: comprobantesPendientes,
    solicitudes: solicitudes,
    atenderSolicitud: atenderSolicitud,
    politicas: politicas,
    guardarPolitica: guardarPolitica,
    crearPolitica: crearPolitica,
    borrarPolitica: borrarPolitica,
    crearExperiencia: crearExperiencia,
    borrarExperiencia: borrarExperiencia,
    guardarExperiencia: guardarExperiencia,
    aceptacionesDe: aceptacionesDe,
    dineroDe: dineroDe,
    validarPago: validarPago,
    rechazarPago: rechazarPago,
    registrarPago: registrarPago,
    enlaceDePago: enlaceDePago,
    refrescarChecklist: refrescarChecklist,
    // El panel trabaja con claves propias; la base con sus ids. Esto traduce.
    idReal: (tabla, clave) => ref(tabla, clave) ||
      (ES_UUID.test(String(clave)) ? String(clave) : null),
    pedirDisponibilidad: pedirDisponibilidad,
    disponibilidades: disponibilidades,
    cancelarDisponibilidad: cancelarDisponibilidad,
    pagoAlPropietario: pagoAlPropietario,
    avisoDelDia: avisoDelDia,
    marcarAvisoEnviado: marcarAvisoEnviado,
    verComprobante: verComprobante,
    ultimoMovimiento: ultimoMovimiento, buscarHistorial: buscarHistorial,
    subirEvidencia: subirEvidencia,
    verEvidencia: verEvidencia,
    borrarEvidencia: borrarEvidencia,
    // Fotos y PDFs: se suben y se borran al momento, no por diferencias.
    subirArchivo: subirArchivo,
    borrarArchivo: borrarArchivo,
    actualizarArchivo: actualizarArchivo,
    urlArchivo: urlPublica,
    guardarContenido: guardarContenido,
    borrarContenido: borrarContenido,
    subirDeContenido: subirDeContenido
  };
})();
