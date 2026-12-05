-- Mis gastos Wallet: SaveMoney, cuotas, gastos fijos y correos del banco / Mercado Pago.
-- Los correos los leemos nosotros (Gmail + Apps Script), no SaveMoney.

-- 1. gastos: cuotas, gasto fijo, correo de origen ---------------------------------------
alter table public.gastos
  add column if not exists cuota_numero int,
  add column if not exists cuotas_total int,
  add column if not exists compra_id text,
  add column if not exists recurrente_id text,
  add column if not exists correo_id bigint;
alter table public.gastos drop constraint if exists gastos_categoria_check;
alter table public.gastos add constraint gastos_categoria_check check (char_length(categoria) <= 60);
alter table public.gastos drop constraint if exists gastos_cuotas_check;
alter table public.gastos add constraint gastos_cuotas_check
  check (cuotas_total is null or (cuotas_total between 2 and 60 and cuota_numero between 1 and cuotas_total));
create unique index if not exists gastos_savemoney_id_key on public.gastos (savemoney_id) where savemoney_id is not null;
create index if not exists gastos_creado_idx on public.gastos (creado);
create index if not exists gastos_compra_idx on public.gastos (compra_id) where compra_id is not null;

-- El atajo del iPhone solo puede insertar pagos de Wallet (antes podía saltarse el límite cambiando origen).
drop policy if exists "gastos atajo inserta con token y bajo limite" on public.gastos;
create policy "gastos atajo inserta con token y bajo limite" on public.gastos for insert to anon
  with check (origen = 'wallet' and savemoney_id is null and compra_id is null and cuotas_total is null
              and recurrente_id is null and correo_id is null and private.token_ok() and private.bajo_limite());

-- 2. Gastos fijos (de SaveMoney o creados aquí) ------------------------------------------
create table if not exists public.recurrentes (
  id text primary key,
  nombre text not null check (char_length(nombre) <= 80),
  categoria text check (char_length(categoria) <= 60),
  frecuencia text not null default 'mensual' check (frecuencia in ('mensual', 'semanal', 'quincenal', 'anual')),
  dia_del_mes int check (dia_del_mes between 1 and 31),
  dia_semana int check (dia_semana between 0 and 6),
  monto numeric not null check (monto >= 0 and monto <= 50000000),
  activo boolean not null default true,
  origen text not null default 'manual' check (origen in ('savemoney', 'manual')),
  proximo_cobro date,
  actualizado timestamptz not null default now()
);
alter table public.recurrentes enable row level security;

-- 3. Correos (Gmail recibe también lo reenviado desde Outlook e iCloud) -------------------
create table if not exists public.correos (
  id bigint generated always as identity primary key,
  message_id text not null unique check (char_length(message_id) <= 300),
  remitente text,
  asunto text,
  cuerpo text,
  recibido timestamptz not null default now(),
  estado text not null default 'nuevo' check (estado in ('nuevo', 'gasto', 'duplicado', 'ignorado', 'no_entendido')),
  motivo text,
  monto numeric,
  moneda text,
  comercio text,
  gasto_id bigint references public.gastos (id) on delete set null,
  creado timestamptz not null default now()
);
alter table public.correos enable row level security;
create index if not exists correos_recibido_idx on public.correos (recibido);
alter table public.gastos drop constraint if exists gastos_correo_fk;
alter table public.gastos add constraint gastos_correo_fk foreign key (correo_id) references public.correos (id) on delete set null;

-- Segundo token, solo para el script de Gmail (el del atajo sigue igual).
alter table private.config drop constraint if exists config_id_check;
alter table private.config add column if not exists nombre text;
update private.config set nombre = coalesce(nombre, 'atajo iphone') where id = 1;
-- El token del script de Gmail se guarda aparte (solo su hash sha256):
-- insert into private.config (id, token_hash, nombre) values (2, encode(extensions.digest('<token>', 'sha256'), 'hex'), 'script gmail');

-- 4. Leer un correo y convertirlo en gasto -----------------------------------------------
create or replace function private.banco_de(x text) returns text language sql immutable set search_path = '' as $$
  select case when x ~ 'mercado ?pago' then 'Mercado Pago' when x ~ 'scotiabank' then 'Scotiabank'
              when x ~ 'bancochile|banco de chile' then 'Banco de Chile' when x ~ 'santander' then 'Santander'
              when x ~ 'bancoestado|banco estado' then 'BancoEstado' when x ~ 'falabella|cmr' then 'CMR Falabella'
              when x ~ 'itau|itaú' then 'Itaú' when x ~ '\mbci\M' then 'BCI' when x ~ 'tenpo' then 'Tenpo' end
$$;

create or replace function private.procesar_correo(p_id bigint) returns text
language plpgsql security definer set search_path = '' as $$
declare
  c public.correos;
  asu text; t text; tl text; m text[];
  v_tipo text; v_monto numeric; v_moneda text := 'CLP'; v_com text; v_banco text; v_last4 text;
  v_transf boolean; v_dup bigint; v_gid bigint;
  gasto_re constant text := '(compra (realizada|aprobada|por|con|en)|realizaste una compra|se (ha )?realizado una compra|cargo (en|a) tu|pagaste|pago (realizado|aprobado|exitoso|efectuado)|transferencia (realizada|enviada|exitosa|de fondos|a terceros)|transferiste|enviaste|comprobante de (transferencia|pago)|giro (en|de) |avance en efectivo|compra internacional)';
  ingreso_re constant text := '(recibiste|te (transfiri[oó]|transfirieron|envi[oó]|enviaron|pag[oó]|pagaron|deposit[oó]|depositaron)\M|abono|dep[oó]sito (recibido|en tu)|devoluci[oó]n|reembolso|reversa|anulaci[oó]n|ingres[oó] (dinero|plata)|transferencia recibida|te lleg[oó])';
  ruido_re constant text := '(c[oó]digo de (verificaci|seguridad|acceso)|clave din[aá]mica|inicio de sesi[oó]n|nuevo dispositivo|contrase[ñn]a|estado de cuenta|cartola|promoci[oó]n|cyber|black friday|te invitamos|aprovecha|beneficio exclusivo)';
begin
  select * into c from public.correos where id = p_id;
  if not found then return 'no existe'; end if;
  asu := regexp_replace(coalesce(c.asunto, ''), '\s+', ' ', 'g');
  t := regexp_replace(asu || ' . ' || coalesce(c.cuerpo, ''), '\s+', ' ', 'g');
  tl := lower(t);

  -- Tipo: manda el asunto; si el asunto no dice nada, el cuerpo.
  v_tipo := case when lower(asu) ~ ingreso_re then 'ingreso' when lower(asu) ~ gasto_re then 'gasto'
                 when lower(asu) ~ ruido_re then 'ruido'
                 when tl ~ ingreso_re and tl !~ gasto_re then 'ingreso' when tl ~ gasto_re then 'gasto'
                 else 'ruido' end;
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
revoke all on function private.banco_de(text) from public, anon, authenticated;

-- Entrada pública para el script de Gmail (exige el token en el encabezado x-gasto-token).
create or replace function public.registrar_correo(p_message_id text, p_remitente text, p_asunto text, p_cuerpo text, p_recibido timestamptz default null)
returns text language plpgsql security definer set search_path = '' as $$
declare v_id bigint;
begin
  if not private.token_ok() then raise exception 'token inválido' using errcode = '42501'; end if;
  if coalesce(p_message_id, '') = '' then raise exception 'falta message_id'; end if;
  if (select count(*) from public.correos where creado > now() - interval '1 minute') >= 60
     or (select count(*) from public.correos where creado > now() - interval '1 day') >= 1500 then
    raise exception 'demasiados correos, intenta más tarde' using errcode = 'P0001';
  end if;
  insert into public.correos (message_id, remitente, asunto, cuerpo, recibido)
  values (left(p_message_id, 300), left(p_remitente, 200), left(p_asunto, 300), left(p_cuerpo, 6000),
          greatest(least(coalesce(p_recibido, now()), now()), now() - interval '60 days'))
  on conflict (message_id) do nothing
  returning id into v_id;
  if v_id is null then return 'repetido'; end if;
  return private.procesar_correo(v_id);
end $$;
revoke all on function public.registrar_correo(text, text, text, text, timestamptz) from public, authenticated;
grant execute on function public.registrar_correo(text, text, text, text, timestamptz) to anon;

-- Si el correo del banco llegó antes que el pago de Wallet, se queda el de Wallet (trae mejor el comercio).
create or replace function private.wallet_quita_duplicado() returns trigger
language plpgsql security definer set search_path = '' as $$
declare d record;
begin
  select g.id, g.correo_id into d from public.gastos g
   where g.origen = 'correo' and g.moneda = new.moneda and abs(g.monto - new.monto) < 1
     and g.creado between new.creado - interval '30 minutes' and new.creado + interval '30 minutes'
   order by abs(extract(epoch from g.creado - new.creado)) limit 1;
  if d.id is not null then
    update public.correos set estado = 'duplicado', motivo = 'llegó también por Wallet', gasto_id = new.id where id = d.correo_id;
    delete from public.gastos where id = d.id;
  end if;
  return null;
end $$;
revoke all on function private.wallet_quita_duplicado() from public, anon, authenticated;
drop trigger if exists gastos_wallet_dedup on public.gastos;
create trigger gastos_wallet_dedup after insert on public.gastos
  for each row when (new.origen = 'wallet') execute function private.wallet_quita_duplicado();

-- 5. Importar SaveMoney (lo llama el artefacto con lo que lee del conector) ------------------
-- p = {movs: [[id, fecha, hora, monto_clp, descripcion, categoria, origen, cuota, de, compra_id, recurrente_id, banco, tarjeta]...],
--      recs: [[id, nombre, categoria, frecuencia, dia_del_mes, dia_semana, monto_clp, activo, proximo_cobro]...],
--      cats: [nombre...]}
create or replace function private.importar_savemoney(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  r jsonb; v_creado timestamptz; v_id bigint; v_origen text; ids text[]; rids text[];
  n_ins int := 0; n_upd int := 0; n_link int := 0; n_del int := 0; n_rec int := 0; v_cat text;
begin
  if jsonb_typeof(p -> 'movs') <> 'array' or jsonb_typeof(p -> 'recs') <> 'array' then raise exception 'payload inválido'; end if;
  select coalesce(array_agg(x ->> 0), '{}') into ids from jsonb_array_elements(p -> 'movs') x;
  -- Protección: una lectura vacía o recortada no puede borrar el historial.
  if cardinality(ids) < 0.5 * (select count(*) from public.gastos where origen = 'savemoney') then
    raise exception 'SaveMoney devolvió muy pocos movimientos (%), no sincronizo', cardinality(ids);
  end if;

  for r in select * from jsonb_array_elements(p -> 'movs') loop
    continue when coalesce((r ->> 3)::numeric, 0) <= 0;
    v_creado := ((r ->> 1) || ' ' || coalesce(nullif(r ->> 2, ''), '12:00'))::timestamp at time zone 'America/Santiago';
    v_cat := nullif(nullif(r ->> 5, ''), 'Sin categoría');
    v_id := null; v_origen := null;
    select id, origen into v_id, v_origen from public.gastos where savemoney_id = r ->> 0;
    if v_id is not null then
      if v_origen = 'savemoney' then
        update public.gastos g set monto = least((r ->> 3)::numeric, 50000000), comercio = left(r ->> 4, 120), categoria = left(v_cat, 60),
               creado = v_creado, cuota_numero = (r ->> 7)::int, cuotas_total = (r ->> 8)::int, compra_id = r ->> 9,
               recurrente_id = r ->> 10, tarjeta = left(coalesce(private.banco_de(replace(nullif(r ->> 11, ''), '-', ' ')), nullif(r ->> 11, '')), 120), sincronizado_at = now()
         where g.id = v_id and (g.monto, g.comercio, g.categoria, g.creado, g.cuota_numero, g.cuotas_total, g.compra_id, g.recurrente_id)
               is distinct from (least((r ->> 3)::numeric, 50000000), left(r ->> 4, 120), left(v_cat, 60), v_creado, (r ->> 7)::int, (r ->> 8)::int, r ->> 9, r ->> 10);
        if found then n_upd := n_upd + 1; end if;
      else
        update public.gastos set categoria = coalesce(categoria, left(v_cat, 60)), recurrente_id = coalesce(recurrente_id, r ->> 10) where id = v_id;
      end if;
      continue;
    end if;
    -- ¿Ya llegó por Wallet, correo o a mano? Mismo monto, ±1 día: se enlaza en vez de duplicar.
    if r ->> 9 is null then
      select g.id into v_id from public.gastos g
       where g.savemoney_id is null and g.origen in ('wallet', 'correo', 'manual') and g.compra_id is null and g.moneda = 'CLP'
         and abs(g.monto - (r ->> 3)::numeric) < 1
         and (g.creado at time zone 'America/Santiago')::date between (r ->> 1)::date - 1 and (r ->> 1)::date + 1
       order by abs(extract(epoch from g.creado - v_creado)) limit 1;
      if v_id is not null then
        update public.gastos set savemoney_id = r ->> 0, sync_nota = 'enlazado', sincronizado_at = now(),
               categoria = coalesce(categoria, left(v_cat, 60)), recurrente_id = coalesce(recurrente_id, r ->> 10)
         where id = v_id;
        n_link := n_link + 1;
        continue;
      end if;
    end if;
    insert into public.gastos (monto, moneda, comercio, tarjeta, nombre, origen, categoria, creado, savemoney_id, sync_nota, sincronizado_at,
                               cuota_numero, cuotas_total, compra_id, recurrente_id)
    values (least((r ->> 3)::numeric, 50000000), 'CLP', left(r ->> 4, 120), left(coalesce(private.banco_de(replace(nullif(r ->> 11, ''), '-', ' ')), nullif(r ->> 11, '')), 120), left(r ->> 6, 120), 'savemoney', left(v_cat, 60),
            v_creado, r ->> 0, 'importado', now(), (r ->> 7)::int, (r ->> 8)::int, r ->> 9, r ->> 10);
    n_ins := n_ins + 1;
  end loop;

  -- Lo que se borró en SaveMoney se borra aquí; lo enlazado vuelve a quedar suelto.
  delete from public.gastos where origen = 'savemoney' and not (savemoney_id = any (ids));
  get diagnostics n_del = row_count;
  update public.gastos set savemoney_id = null, sync_nota = null where origen <> 'savemoney' and savemoney_id is not null and not (savemoney_id = any (ids));

  -- Gastos fijos
  select coalesce(array_agg(x ->> 0), '{}') into rids from jsonb_array_elements(p -> 'recs') x;
  for r in select * from jsonb_array_elements(p -> 'recs') loop
    insert into public.recurrentes (id, nombre, categoria, frecuencia, dia_del_mes, dia_semana, monto, activo, origen, proximo_cobro, actualizado)
    values (r ->> 0, left(r ->> 1, 80), left(nullif(r ->> 2, ''), 60), coalesce(nullif(r ->> 3, ''), 'mensual'), (r ->> 4)::int, (r ->> 5)::int,
            least(greatest(coalesce((r ->> 6)::numeric, 0), 0), 50000000), coalesce((r ->> 7)::int, 1) = 1, 'savemoney', (r ->> 8)::date, now())
    on conflict (id) do update set nombre = excluded.nombre, categoria = excluded.categoria, frecuencia = excluded.frecuencia,
       dia_del_mes = excluded.dia_del_mes, dia_semana = excluded.dia_semana, monto = excluded.monto, activo = excluded.activo,
       proximo_cobro = excluded.proximo_cobro, actualizado = now();
    n_rec := n_rec + 1;
  end loop;
  delete from public.recurrentes where origen = 'savemoney' and not (id = any (rids));

  insert into public.ajustes (clave, valor) values ('categorias', coalesce(p -> 'cats', '[]'))
    on conflict (clave) do update set valor = excluded.valor, actualizado = now();
  insert into public.ajustes (clave, valor)
    values ('sync_savemoney', jsonb_build_object('at', now(), 'movs', cardinality(ids), 'nuevos', n_ins, 'cambiados', n_upd, 'enlazados', n_link, 'borrados', n_del, 'fijos', n_rec))
    on conflict (clave) do update set valor = excluded.valor, actualizado = now();
  return jsonb_build_object('movs', cardinality(ids), 'nuevos', n_ins, 'cambiados', n_upd, 'enlazados', n_link, 'borrados', n_del, 'fijos', n_rec);
end $$;
revoke all on function private.importar_savemoney(jsonb) from public, anon, authenticated;

-- 6. Solo el atajo (inserción directa con la clave pública) usa la hora del servidor;
--    las funciones internas (correos, SaveMoney) traen su propia fecha.
create or replace function private.gastos_antes_de_insertar() returns trigger language plpgsql set search_path = '' as $$
begin
  new.monto := coalesce(new.monto, private.parse_monto(new.monto_texto));
  if new.monto_texto ~* '(US|USD|U\$S)' then new.moneda := 'USD'; end if;
  if current_user = 'anon' then new.creado := now(); end if;
  return new;
end $$;

-- 7. Las tablas nuevas no se leen con la clave pública (RLS sin políticas, y además sin permisos).
revoke all on public.correos, public.recurrentes from anon, authenticated;

-- 8. Período de facturación del 24 al 23, como SaveMoney (el artefacto lo actualiza al sincronizar).
insert into public.ajustes (clave, valor) values ('periodo', '{"inicio": 24}') on conflict (clave) do nothing;
