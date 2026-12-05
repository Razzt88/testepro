-- 003: gasto hormiga marcado a mano, resumen del período y alarma de presupuesto (la usa el script de Gmail).

-- null = lo decide la regla automática; true/false = lo marcó Francisco y eso manda.
alter table public.gastos add column if not exists hormiga boolean;

-- Período de facturación en curso (del día de inicio al día anterior del mes siguiente), en hora de Chile.
create or replace function private.periodo_actual(out p text, out desde date, out hasta date, out hoy date)
language plpgsql stable security definer set search_path = '' as $$
declare ini int; ref date;
begin
  hoy := (now() at time zone 'America/Santiago')::date;
  ini := coalesce((select (valor ->> 'inicio')::int from public.ajustes where clave = 'periodo'), 1);
  ini := least(greatest(ini, 1), 28);
  ref := case when extract(day from hoy) >= ini then hoy else (hoy - interval '1 month')::date end;
  desde := date_trunc('month', ref)::date + (ini - 1);
  hasta := (desde + interval '1 month')::date - 1;
  p := to_char(hasta, 'YYYY-MM');
end $$;

-- Cómo va el período: gastado hasta hoy, cuotas que faltan, gastos fijos sin pagar, presupuesto.
create or replace function private.resumen_periodo() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare per record; v_gast numeric; v_cuo numeric; v_fij numeric; v_pres numeric;
begin
  select * into per from private.periodo_actual();
  select coalesce(sum(monto), 0) into v_gast from public.gastos
   where moneda = 'CLP' and (creado at time zone 'America/Santiago')::date between per.desde and per.hoy;
  select coalesce(sum(monto), 0) into v_cuo from public.gastos
   where moneda = 'CLP' and cuotas_total is not null and (creado at time zone 'America/Santiago')::date between per.hoy + 1 and per.hasta;
  select coalesce(sum(r.monto), 0) into v_fij from public.recurrentes r
   where r.activo and r.frecuencia = 'mensual' and r.dia_del_mes is not null
     and not exists (select 1 from public.gastos g where g.recurrente_id = r.id
                     and (g.creado at time zone 'America/Santiago')::date between per.desde and per.hasta);
  v_pres := nullif((select (valor ->> 'monto')::numeric from public.ajustes where clave = 'presupuesto'), 0);
  return jsonb_build_object('periodo', per.p, 'desde', per.desde, 'hasta', per.hasta, 'dias_quedan', per.hasta - per.hoy + 1,
    'gastado', v_gast, 'cuotas_pendientes', v_cuo, 'fijos_pendientes', v_fij, 'presupuesto', v_pres);
end $$;

-- Alarma: avisa una vez por nivel (75 %, 90 %, 100 %) en cada período, y una vez si lo comprometido
-- (gastado + cuotas y fijos que faltan) ya supera el presupuesto. Devuelve null si no hay nada nuevo.
create or replace function public.alerta_presupuesto() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r jsonb; a jsonb; v_pres numeric; v_gast numeric; v_comp numeric; v_nivel int; v_prev int; v_mes text;
        v_quedan int; v_libre numeric; v_asunto text; v_msj text; v_comp_avisado boolean;
begin
  if not private.token_ok() then raise exception 'token inválido' using errcode = '42501'; end if;
  r := private.resumen_periodo();
  v_pres := (r ->> 'presupuesto')::numeric;
  if v_pres is null then return null; end if;
  v_gast := (r ->> 'gastado')::numeric;
  v_comp := v_gast + (r ->> 'cuotas_pendientes')::numeric + (r ->> 'fijos_pendientes')::numeric;
  v_quedan := (r ->> 'dias_quedan')::int;
  v_mes := (array['enero','febrero','marzo','abril','mayo','junio','julio','agosto','septiembre','octubre','noviembre','diciembre'])[substr(r ->> 'periodo', 6, 2)::int];
  v_nivel := case when v_gast >= v_pres then 100 when v_gast >= v_pres * 0.9 then 90 when v_gast >= v_pres * 0.75 then 75 else 0 end;
  a := (select valor from public.ajustes where clave = 'alerta');
  if a ->> 'periodo' is distinct from r ->> 'periodo' then a := jsonb_build_object('periodo', r ->> 'periodo', 'nivel', 0, 'comp', false); end if;
  v_prev := coalesce((a ->> 'nivel')::int, 0);
  v_comp_avisado := coalesce((a ->> 'comp')::boolean, false);
  v_libre := v_pres - v_comp;

  if v_nivel > v_prev then
    v_asunto := case v_nivel when 100 then 'Pasaste tu presupuesto de ' || v_mes
                else 'Vas en el ' || v_nivel || ' % de tu presupuesto de ' || v_mes end;
    v_msj := 'Gastaste ' || private.clp(v_gast) || ' de ' || private.clp(v_pres) || ' en el período del '
      || to_char((r ->> 'desde')::date, 'DD/MM') || ' al ' || to_char((r ->> 'hasta')::date, 'DD/MM') || '.' || chr(10)
      || case when v_nivel = 100 then 'Te pasaste por ' || private.clp(v_gast - v_pres) || '.'
         when v_libre > 0 then 'Después de las cuotas y gastos fijos que faltan, te quedan ' || private.clp(v_libre)
              || ' para ' || v_quedan || ' días: ' || private.clp(v_libre / greatest(v_quedan, 1)) || ' por día.'
         else 'Con las cuotas y gastos fijos que faltan (' || private.clp(v_comp - v_gast) || ') ya no queda presupuesto.' end;
    a := jsonb_set(a, '{nivel}', to_jsonb(v_nivel));
    if v_comp > v_pres then a := jsonb_set(a, '{comp}', 'true'); end if;
  elsif v_comp > v_pres and not v_comp_avisado and v_nivel < 100 then
    v_asunto := 'Lo comprometido ya pasa tu presupuesto de ' || v_mes;
    v_msj := 'Llevas ' || private.clp(v_gast) || ' gastado y faltan ' || private.clp(v_comp - v_gast)
      || ' en cuotas y gastos fijos: en total ' || private.clp(v_comp) || ', ' || private.clp(v_comp - v_pres)
      || ' sobre tu presupuesto de ' || private.clp(v_pres) || '.';
    a := jsonb_set(a, '{comp}', 'true');
  else
    return null;
  end if;

  insert into public.ajustes (clave, valor) values ('alerta', a)
    on conflict (clave) do update set valor = excluded.valor, actualizado = now();
  return jsonb_build_object('asunto', v_asunto, 'mensaje', v_msj || chr(10) || chr(10) || 'Mira el detalle en tu artefacto Mis gastos Wallet.');
end $$;
revoke all on function public.alerta_presupuesto() from public, authenticated;
grant execute on function public.alerta_presupuesto() to anon;

create or replace function private.clp(n numeric) returns text language sql immutable set search_path = '' as $$
  select '$' || replace(to_char(round(n), 'FM999G999G999G990'), ',', '.')
$$;

revoke all on function private.periodo_actual() from public, anon, authenticated;
revoke all on function private.resumen_periodo() from public, anon, authenticated;
revoke all on function private.clp(numeric) from public, anon, authenticated;
