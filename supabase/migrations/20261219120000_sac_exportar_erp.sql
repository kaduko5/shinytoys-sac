-- Cópia SAC → ERP (unificar chamados e tarefas no ERP).
-- O SAC continua gravando aqui; o ERP busca de tempos em tempos o que mudou desde a última cópia.

-- updated_at sempre atualizado (qualquer mudança no chamado ou nos itens)
create or replace function sac.tg_ticket_updated_at() returns trigger language plpgsql set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;
drop trigger if exists tickets_updated_at on sac.tickets;
create trigger tickets_updated_at before update on sac.tickets for each row execute function sac.tg_ticket_updated_at();

create or replace function sac.tg_itens_toca_ticket() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update sac.tickets set updated_at = now() where id = coalesce(new.ticket_id, old.ticket_id);
  return null;
end $$;
drop trigger if exists ticket_itens_toca_ticket on sac.ticket_itens;
create trigger ticket_itens_toca_ticket after insert or update or delete on sac.ticket_itens
  for each row execute function sac.tg_itens_toca_ticket();

-- leitura incremental para o ERP: chamados alterados depois de p_desde (ordem crescente de updated_at)
-- Só service_role (servidor do ERP). Nunca exposto ao navegador.
create or replace function public.sac_exportar_erp(p_desde timestamptz default '-infinity', p_limite integer default 500)
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(r order by r.atualizado_em), '[]'::jsonb) from (
    select
      t.id as sac_id, t.protocolo, 'sac' as origem, t.publico, t.canal_origem as canal,
      t.status, sac._rotulo_status(t.status) as status_rotulo, t.prioridade,
      t.setor_id as departamento_id, s.nome as departamento,
      tp.codigo as tipo_codigo, tp.nome as tipo, t.categoria,
      t.assunto as titulo, t.descricao, t.solucao, t.cancelado_motivo,
      t.pedido, t.nf, t.transportadora, t.vendedor, t.seguidores,
      t.proxima_acao, t.proxima_acao_em, t.prazo,
      a.nome as responsavel, a.email as responsavel_email,
      t.aberto_em, t.primeira_resposta_em, t.resolvido_em, t.fechado_em, t.cancelado_em,
      t.sla_primeira_resposta_vence_em, t.sla_resolucao_vence_em,
      sac._sla_atrasado(t.status, t.primeira_resposta_em, t.sla_primeira_resposta_vence_em, t.sla_resolucao_vence_em) as atrasado,
      t.checklist, t.updated_at as atualizado_em,
      jsonb_build_object(
        'sac_cliente_id', cl.id, 'razao_social', cl.razao_social, 'nome_fantasia', cl.nome_fantasia,
        'cnpj', cl.cnpj, 'cnpj_digitos', nullif(regexp_replace(coalesce(cl.cnpj,''), '\D', '', 'g'), ''),
        'codigo', cl.codigo, 'portal_chave', cl.portal_chave, 'vendedor', cl.vendedor,
        'whatsapp', (select cc.valor from sac.contatos_cliente cc where cc.cliente_id = cl.id and cc.tipo = 'whatsapp' order by cc.principal desc limit 1),
        'email', (select cc.valor from sac.contatos_cliente cc where cc.cliente_id = cl.id and cc.tipo = 'email' order by cc.created_at desc limit 1)
      ) as cliente,
      coalesce((select jsonb_agg(jsonb_build_object('sac_item_id', i.id, 'sku', i.sku, 'produto', i.produto, 'quantidade', i.quantidade,
                 'divergencia', i.divergencia, 'fabricante', i.fabricante, 'valor_unit', i.valor_unit, 'obs', i.obs, 'criado_em', i.criado_em)
                 order by i.criado_em) from sac.ticket_itens i where i.ticket_id = t.id), '[]'::jsonb) as itens,
      (select coalesce(sum(i.quantidade * coalesce(i.valor_unit,0)),0) from sac.ticket_itens i where i.ticket_id = t.id) as prejuizo,
      'https://sacshinyt.netlify.app' as link_sac
    from sac.tickets t
    left join sac.setores s on s.id = t.setor_id
    left join sac.tipos_ticket tp on tp.id = t.tipo_id
    left join sac.atendentes a on a.id = t.atribuido_a
    left join sac.clientes cl on cl.id = t.cliente_id
    where t.updated_at > coalesce(p_desde, '-infinity') and t.mesclado_em is null
    order by t.updated_at
    limit least(greatest(coalesce(p_limite, 500), 1), 2000)
  ) r;
$$;
revoke all on function public.sac_exportar_erp(timestamptz, integer) from public, anon, authenticated;
grant execute on function public.sac_exportar_erp(timestamptz, integer) to service_role;
