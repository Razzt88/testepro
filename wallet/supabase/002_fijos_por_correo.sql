-- 002: cobros de gastos fijos que llegan por correo o Wallet, y correos dudosos del banco quedan por revisar.

-- Palabras con que el banco nombra cada gasto fijo (además del nombre). SaveMoney no las pisa al sincronizar.
alter table public.recurrentes add column if not exists palabras text[] not null default '{}';
update public.recurrentes set palabras = case lower(nombre)
    when 'chatgpt' then '{openai,chatgpt}' when 'claude' then '{anthropic,claude}' when 'icloud' then '{icloud,apple.com/bill}'
    when 'gym' then '{gym,smart fit,smartfit,sportlife,energy,pacific}' when 'plan celular' then '{entel,wom,movistar,claro,virgin}'
    when 'starlink y internet depa' then '{starlink}' else palabras end
  where palabras = '{}';

-- Enlaza un gasto con el gasto fijo que corresponde, si calza y ese fijo no tiene ya un pago cerca de esa fecha.
create or replace function private.enlazar_recurrente(p_gid bigint) returns text
language plpgsql security definer set search_path = '' as $$
declare g public.gastos; v_txt text; v_dia int; v_rid text;
begin
  select * into g from public.gastos where id = p_gid;
  if g.id is null or g.recurrente_id is not null or g.compra_id is not null or g.moneda <> 'CLP' then return null; end if;
  v_txt := lower(coalesce(g.comercio, '') || ' ' || coalesce(g.nombre, ''));
  v_dia := extract(day from g.creado at time zone 'America/Santiago')::int;
  select r.id into v_rid from public.recurrentes r
   cross join lateral (select exists (select 1 from unnest(r.palabras || array(select w from regexp_split_to_table(lower(r.nombre), '\s+') w where length(w) >= 4)) w
                                      where v_txt like '%' || w || '%') as nombre_ok) n
   where r.activo and r.monto > 0
     and ((n.nombre_ok and g.monto between r.monto * 0.7 and r.monto * 1.3)
       or (abs(g.monto - r.monto) <= greatest(r.monto * 0.03, 100)
           and r.dia_del_mes is not null and least(abs(v_dia - r.dia_del_mes), 31 - abs(v_dia - r.dia_del_mes)) <= 4))
     and not exists (select 1 from public.gastos x where x.recurrente_id = r.id and x.id <> g.id
                      and x.creado between g.creado - interval '20 days' and g.creado + interval '20 days')
   order by n.nombre_ok desc, abs(g.monto - r.monto) limit 1;
  if v_rid is not null then update public.gastos set recurrente_id = v_rid where id = p_gid; end if;
  return v_rid;
end $$;
revoke all on function private.enlazar_recurrente(bigint) from public, anon, authenticated;

create or replace function private.gastos_enlaza_fijo() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform private.enlazar_recurrente(new.id);
  return null;
end $$;
revoke all on function private.gastos_enlaza_fijo() from public, anon, authenticated;
drop trigger if exists gastos_enlaza_fijo on public.gastos;
create trigger gastos_enlaza_fijo after insert on public.gastos
  for each row when (new.origen in ('wallet', 'correo') and new.recurrente_id is null and new.compra_id is null)
  execute function private.gastos_enlaza_fijo();

create or replace function private.procesar_correo(p_id bigint) returns text
language plpgsql security definer set search_path = '' as $$
declare
  c public.correos;
  asu text; t text; tl text; m text[];
  v_tipo text; v_monto numeric; v_moneda text := 'CLP'; v_com text; v_banco text; v_last4 text;
  v_transf boolean; v_dup bigint; v_gid bigint;
  gasto_re constant text := '(compra (realizada|aprobada|por|con|en)|realizaste una compra|se (ha )?realizado una compra|se (ha )?realizado un (cargo|pago)|cargo (en|a) (tu|su)|cargo autom[aá]tico|pago autom[aá]tico|cargo recurrente|pagaste|pago (realizado|aprobado|exitoso|efectuado)|transferencia (realizada|enviada|exitosa|de fondos|a terceros)|transferiste|enviaste|comprobante de (transferencia|pago)|giro (en|de) |avance en efectivo|compra internacional)';
  ingreso_re constant text := '(recibiste|te (transfiri[oó]|transfirieron|envi[oó]|enviaron|pag[oó]|pagaron|deposit[oó]|depositaron)\M|abono|dep[oó]sito (recibido|en tu)|devoluci[oó]n|reembolso|reversa|anulaci[oó]n|ingres[oó] (dinero|plata)|transferencia recibida|te lleg[oó])';
  ingreso_fuerte constant text := '(fondos recibid|transferencia recibid|(has|ha) recibido (una )?(transferencia|un (dep[oó]sito|abono|pago))|(te|le) (han|hemos) (transferido|depositado|abonado))';
  ruido_re constant text := '(c[oó]digo de (verificaci|seguridad|acceso)|clave din[aá]mica|inicio de sesi[oó]n|nuevo dispositivo|contrase[ñn]a|estado de cuenta|cartola|promoci[oó]n|cyber|black|te invitamos|aprovecha|beneficio|descuento|dcto|regalo|cashback|sorteo|oferta|gana |novedad|conoce|descubre|encuesta|actualiza(mos)? (tus|nuestros)|t[eé]rminos y condiciones)';
begin
  select * into c from public.correos where id = p_id;
  if not found then return 'no existe'; end if;
  asu := regexp_replace(coalesce(c.asunto, ''), '\s+', ' ', 'g');
  t := regexp_replace(asu || ' . ' || coalesce(c.cuerpo, ''), '\s+', ' ', 'g');
  tl := lower(t);

  -- Tipo: manda el asunto; si el asunto no dice nada, el cuerpo.
  v_tipo := case when lower(asu) ~ ingreso_re then 'ingreso' when lower(asu) ~ gasto_re then 'gasto'
                 when lower(asu) ~ ruido_re then 'ruido'
                 when tl ~ ingreso_fuerte then 'ingreso'
                 when tl ~ ingreso_re and tl !~ gasto_re then 'ingreso' when tl ~ gasto_re then 'gasto'
                 else 'ruido' end;
  -- Un correo del banco o de Mercado Pago con un monto, que no supe clasificar, queda por revisar (no se pierde en silencio).
  if v_tipo = 'ruido' and private.banco_de(lower(coalesce(c.remitente, ''))) is not null and lower(asu) !~ ruido_re
     and t ~ '(US\$|USD|\$)\s?[0-9]' then
    update public.correos set estado = 'no_entendido', motivo = 'no supe si es un gasto' where id = p_id;
    return 'no_entendido';
  end if;
  if v_tipo <> 'gasto' then
    update public.correos set estado = 'ignorado', motivo = case v_tipo when 'ingreso' then 'es un ingreso' else 'no es un movimiento' end where id = p_id;
    return 'ignorado';
  end if;

  v_banco := private.banco_de(lower(coalesce(c.remitente, '')));
  if v_banco is null then v_banco := private.banco_de(tl); end if;
  v_banco := coalesce(v_banco, case when tl ~ 'mach\M' then 'MACH' end);
  v_transf := tl ~ '(transfer|enviaste|giro )';

  -- Monto: primero el que viene rotulado; si no, el primero después de la frase del gasto; si no, el primero.
  m := regexp_match(t, '(?:monto|total|importe|valor)[^$0-9]{0,30}(US\$|USD|\$)\s?([0-9][0-9.,]*)', 'i');
  if m is null then
    m := regexp_match(substr(t, coalesce(nullif(position(substring(tl from gasto_re) in tl), 0), 1)), '(US\$|USD|\$)\s?([0-9][0-9.,]*)', 'i');
  end if;
  if m is null then m := regexp_match(t, '(US\$|USD|\$)\s?([0-9][0-9.,]*)', 'i'); end if;
  if m is not null then
    v_monto := private.parse_monto(rtrim(m[2], '.,'));
    if upper(m[1]) in ('US$', 'USD') then v_moneda := 'USD'; end if;
  end if;
  if v_monto is null or v_monto <= 0 or v_monto > 50000000 then
    update public.correos set estado = 'no_entendido', motivo = 'no encontré el monto' where id = p_id;
    return 'no_entendido';
  end if;

  -- Comercio o destinatario.
  m := regexp_match(t, '(?:comercio|establecimiento|destinatario|beneficiario|nombre del destinatario|pagado a|enviado a)\s*:\s*([^:|$]{2,60}?)(?=\s(?:monto|fecha|rut|banco|tipo|n[uú]mero|cuenta|hora|tarjeta|correo|email|mensaje|comentario)\M|\s{2}|[|]|$)', 'i');
  if m is null then
    -- «Enviaste $25.000 a Juan Pérez», «Pagaste $ 8.490 a RAPPI»: solo palabras con mayúscula inicial.
    m := regexp_match(t, '(?:[Ee]nviaste|[Tt]ransferiste|[Pp]agaste|[Tt]ransferencia de)\s+(?:US\$|USD|\$)?\s?[0-9][0-9.,]*\s+(?:a|para)\s+([A-ZÁÉÍÓÚÑ][^\s.,:;$0-9]*(?:\s[A-ZÁÉÍÓÚÑ][^\s.,:;$0-9]*){0,3})');
  end if;
  if m is null then
    -- «… en FARMACIA CRUZ VERDE el 05/12/2026»: toma lo que sigue a «en» y corta en el, con, a las, por, fecha.
    m := regexp_match(t, '\sen\s+([A-Z][A-Za-z0-9 .*&''/-]{2,80})');
    if m is not null then
      m[1] := regexp_replace(m[1], '\s+(el|con|a las|por|fecha|monto|hora|N°|nro)\M.*$', '', 'i');
      m[1] := regexp_replace(m[1], '[.,;]\s.*$', '');
    end if;
  end if;
  v_com := nullif(btrim(regexp_replace(coalesce(m[1], ''), '\s+', ' ', 'g'), ' .-*'), '');
  if v_com is not null and lower(v_com) ~ '^(tu|su|el|la|los|las|un|una|cuenta|tarjeta)\M' then v_com := null; end if;
  if v_transf then v_com := 'Transferencia' || coalesce(' a ' || v_com, case when v_banco = 'Mercado Pago' then ' Mercado Pago' else '' end);
  else v_com := coalesce(v_com, 'Compra ' || coalesce(v_banco, 'con tarjeta')); end if;
  v_com := left(v_com, 80);
  m := regexp_match(t, '(?:terminad[ao] en|finalizad[ao] en|final en|tarjeta n[°º]\s?)\s*(?:[*xX•]+\s?)?(\d{4})\M', 'i');
  if m is null then m := regexp_match(t, '[*xX•]{2,}\s?(\d{4})\M'); end if;
  v_last4 := m[1];

  update public.correos set monto = v_monto, moneda = v_moneda, comercio = v_com where id = p_id;

  -- ¿Ya está? Wallet o el mismo correo en otro buzón (±30 min), o anotado en SaveMoney (mismo día).
  select g.id into v_dup from public.gastos g
   where g.moneda = v_moneda and abs(g.monto - v_monto) < 1
     and ((g.origen in ('wallet', 'correo') and g.creado between c.recibido - interval '30 minutes' and c.recibido + interval '30 minutes')
       or (g.origen in ('savemoney', 'manual') and (g.creado at time zone 'America/Santiago')::date
             between (c.recibido at time zone 'America/Santiago')::date - 1 and (c.recibido at time zone 'America/Santiago')::date))
     and g.compra_id is null
   order by (g.origen = 'wallet') desc, abs(extract(epoch from g.creado - c.recibido)) limit 1;
  if v_dup is not null then
    update public.correos set estado = 'duplicado', motivo = 'ya estaba registrado', gasto_id = v_dup where id = p_id;
    return 'duplicado';
  end if;

  insert into public.gastos (monto, moneda, comercio, tarjeta, nombre, origen, creado, correo_id)
  values (v_monto, v_moneda, v_com, nullif(btrim(left(coalesce(v_banco, '') || coalesce(' ····' || v_last4, ''), 120)), ''), left(asu, 120), 'correo', c.recibido, p_id)
  returning id into v_gid;
  update public.correos set estado = 'gasto', motivo = null, gasto_id = v_gid where id = p_id;
  return 'gasto';
end $$;
revoke all on function private.procesar_correo(bigint) from public, anon, authenticated;
