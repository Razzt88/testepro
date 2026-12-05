/**
 * Gastos por correo → Supabase (Mis gastos Wallet).
 *
 * Lee en tu Gmail los avisos del banco y de Mercado Pago (también los que reenvían Outlook e iCloud)
 * y los manda a tu Supabase. Allá se decide si es un gasto, un ingreso o publicidad, y se descartan
 * duplicados: el mismo correo en dos buzones, o la compra que ya llegó por el atajo de Wallet.
 *
 * Instalar: pega este archivo en https://script.google.com (proyecto nuevo), escribe tu token en TOKEN,
 * guarda y ejecuta «instalar» una vez (pide permiso para leer Gmail y conectarse a Supabase).
 *
 * Además, cada vuelta revisa el presupuesto: al 75 %, 90 % y 100 % (una vez por nivel en cada período)
 * te manda un correo de alarma, y la app de Gmail te avisa en el celular.
 */

const SUPABASE_URL = 'https://dvshjgnrqednkoemfjxu.supabase.co';
const SUPABASE_KEY = 'sb_publishable_GzJN4ReYcAImpGo1lSdzVg_M1YUK0me'; // clave pública del proyecto
const TOKEN = 'PEGA_AQUI_EL_TOKEN';                                     // secreto: no lo compartas
const CORREO_ALARMAS = 'PEGA_AQUI_TU_GMAIL';                            // a dónde llegan las alarmas de presupuesto

// Remitentes que avisan de gastos. Los reenviados desde Outlook o iCloud se reconocen por el texto.
const REMITENTES = ['scotiabank.cl', 'mercadopago.com', 'mercadopago.cl', 'mercadolibre.cl'];
const PALABRAS_REENVIO = ['"Scotiabank"', '"Mercado Pago"'];
const DIAS_PRIMERA_VEZ = 3;   // la primera vez revisa los últimos 3 días
const MARGEN_MIN = 15;        // vuelve a mirar 15 minutos hacia atrás por si un correo llegó tarde

function revisarCorreos() {
  const props = PropertiesService.getScriptProperties();
  const ultimo = Number(props.getProperty('ultimo')) || Date.now() - DIAS_PRIMERA_VEZ * 864e5;
  const desde = new Date(ultimo - MARGEN_MIN * 60e3);
  const dias = Math.max(1, Math.ceil((Date.now() - desde) / 864e5));
  const busquedas = [
    `newer_than:${dias}d {${REMITENTES.map(r => 'from:' + r).join(' ')}}`,
    `newer_than:${dias}d {subject:fwd subject:rv subject:fw subject:reenviado} {${PALABRAS_REENVIO.join(' ')}}`
  ];
  const vistos = {}, mensajes = [];
  busquedas.forEach(q => GmailApp.search(q, 0, 100).forEach(hilo => hilo.getMessages().forEach(msg => {
    if (!vistos[msg.getId()] && msg.getDate() >= desde) { vistos[msg.getId()] = 1; mensajes.push(msg); }
  })));

  let maxFecha = ultimo, enviados = 0, errores = 0;
  mensajes.forEach(msg => {
    const fecha = msg.getDate();
    const res = UrlFetchApp.fetch(SUPABASE_URL + '/rest/v1/rpc/registrar_correo', {
      method: 'post',
      contentType: 'application/json',
      headers: {apikey: SUPABASE_KEY, 'x-gasto-token': TOKEN},
      payload: JSON.stringify({
        p_message_id: msg.getHeader('Message-ID') || ('gmail:' + msg.getId()),
        p_remitente: msg.getFrom(),
        p_asunto: msg.getSubject(),
        p_cuerpo: (msg.getPlainBody() || '').slice(0, 6000),
        p_recibido: fecha.toISOString()
      }),
      muteHttpExceptions: true
    });
    if (res.getResponseCode() < 300) {
      enviados++;
      if (fecha.getTime() > maxFecha) maxFecha = fecha.getTime();
      console.log(res.getContentText() + ' · ' + msg.getSubject());
    } else {
      errores++;
      console.warn('Supabase respondió ' + res.getResponseCode() + ': ' + res.getContentText() + ' · ' + msg.getSubject());
    }
  });
  // Si algo falló, no avanza: el próximo turno lo reintenta (los repetidos se ignoran solos).
  if (!errores) props.setProperty('ultimo', String(Math.min(maxFecha, Date.now())));
  console.log(`Listo: ${enviados} enviados, ${errores} con error.`);
  revisarPresupuesto();
}

// Alarma de presupuesto: Supabase decide si hay que avisar (y recuerda qué nivel ya avisó).
function revisarPresupuesto() {
  const res = UrlFetchApp.fetch(SUPABASE_URL + '/rest/v1/rpc/alerta_presupuesto', {
    method: 'post', contentType: 'application/json', payload: '{}',
    headers: {apikey: SUPABASE_KEY, 'x-gasto-token': TOKEN}, muteHttpExceptions: true
  });
  if (res.getResponseCode() >= 300) { console.warn('Alarma: Supabase respondió ' + res.getResponseCode() + ': ' + res.getContentText()); return; }
  const a = JSON.parse(res.getContentText() || 'null');
  if (!a || !a.asunto) return;
  GmailApp.sendEmail(CORREO_ALARMAS, '🔔 ' + a.asunto, a.mensaje, {name: 'Mis gastos Wallet'});
  console.log('Alarma enviada: ' + a.asunto);
}

// Ejecuta esta una vez: deja revisarCorreos corriendo cada 5 minutos.
function instalar() {
  ScriptApp.getProjectTriggers().filter(t => t.getHandlerFunction() === 'revisarCorreos').forEach(t => ScriptApp.deleteTrigger(t));
  ScriptApp.newTrigger('revisarCorreos').timeBased().everyMinutes(5).create();
  revisarCorreos();
}

// Para dejar de leer correos.
function desinstalar() {
  ScriptApp.getProjectTriggers().filter(t => t.getHandlerFunction() === 'revisarCorreos').forEach(t => ScriptApp.deleteTrigger(t));
}
