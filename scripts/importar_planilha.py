#!/usr/bin/env python3
"""Lê a planilha Escala_5x2.xlsx (modelo de 4 semanas por setor) e gera:
  dados/escala_planilha.json                                 estrutura usada pelo protótipo
  portal/prototipo/setores.html                              protótipo com os dados embutidos (a partir de setores.template.html)
  supabase/migrations/20261201120100_escala_carga_planilha.sql  carga de colaboradores e do modelo de 4 semanas

Uso: python3 -I scripts/importar_planilha.py caminho/Escala_5x2.xlsx

Na planilha toda célula de dia trabalhado vale 8h24 (42h / 5); zero = folga.
O nome pode trazer uma data entre parênteses, ex. "FULANO (17/11)": vai para `marcacao`.
"""
import collections, datetime, json, pathlib, re, sys
import openpyxl

RAIZ = pathlib.Path(__file__).resolve().parent.parent
SETORES = {'PRODUÇÃO': 'PRODUCAO', 'LOGISTICA': 'LOGISTICA', 'ADMINISTRATIVO': 'ADMINISTRATIVO',
           'COMERCIAL ONLINE': 'COMERCIAL_ONLINE', 'LOJA': 'LOJA'}
MIN_DIA = 504  # 8h24


def trabalha(v):
    if isinstance(v, datetime.timedelta):
        return v.total_seconds() > 0
    if isinstance(v, str):
        return v.replace(' ', '') not in ('=0', '0', '')
    return bool(v)


def ler(xlsx):
    wb = openpyxl.load_workbook(xlsx)
    pessoas = collections.OrderedDict()  # (setor, nome|chave) -> dict
    for ws in wb.worksheets:
        if ws.title not in SETORES:
            continue
        setor, semana, linha = SETORES[ws.title], 0, 0
        for r in ws.iter_rows(values_only=True):
            if r[0] == 'Colaborador':
                semana += 1; linha = 0; continue
            if semana == 0 or r[1] is None or (isinstance(r[0], str) and r[0].startswith('Semana')):
                continue
            linha += 1
            bruto = (r[0] or '').strip()
            m = re.match(r'^(.*?)\s*\((\d{2}/\d{2})\)\s*$', bruto)
            nome = re.sub(r'\s+', ' ', m.group(1) if m else bruto) or None
            # a linha sem nome ocupa a mesma posição nas semanas: chave pela posição
            chave = (setor, f'#{linha}') if nome is None else (setor, nome)
            p = pessoas.setdefault(chave, dict(setor=setor, nome=nome, marcacao=m.group(2) if m else None,
                                               funcao=r[1].strip(), subsetor=r[2].strip(), linha=linha, semanas={}))
            p['semanas'][semana] = [trabalha(v) for v in r[3:10]]
    # junta a linha sem nome com a pessoa que ocupa a mesma posição nas outras semanas
    for chave in [k for k in pessoas if k[1].startswith('#')]:
        orfa = pessoas[chave]
        par = [p for k, p in pessoas.items() if k != chave and p['setor'] == orfa['setor'] and p['linha'] == orfa['linha']
               and not set(p['semanas']) & set(orfa['semanas']) and p['funcao'] == orfa['funcao']]
        if len(par) == 1:
            par[0]['semanas'].update(orfa['semanas'])
            par[0]['obs'] = 'Semana(s) %s sem nome na planilha; atribuída(s) pela posição na lista' % ','.join(map(str, sorted(orfa['semanas'])))
            del pessoas[chave]
    out = list(pessoas.values())
    for p in out:
        p.pop('linha')
        p['semanas'] = [p['semanas'].get(s) for s in range(1, 5)]
    return out


def q(v):
    return 'null' if v is None else "'" + str(v).replace("'", "''") + "'"


def sql(pessoas):
    L = ['-- GERADO por scripts/importar_planilha.py a partir de Escala_5x2.xlsx. Não editar à mão.',
         '-- Colaboradores e o modelo ilustrativo de 4 semanas da planilha (8h24 por dia trabalhado).',
         'begin;', '',
         "insert into public.escala_subsetor (setor, nome) values"]
    subs = sorted({(p['setor'], p['subsetor']) for p in pessoas})
    L.append(',\n'.join(f'  ({q(s)}, {q(n)})' for s, n in subs) + '\non conflict (setor, nome) do nothing;\n')
    L.append('insert into public.escala_colaborador (nome, funcao, setor, subsetor_id, marcacao, observacao) values')
    L.append(',\n'.join(
        f"  ({q(p['nome'] or 'SEM NOME NA PLANILHA')}, {q(p['funcao'])}, {q(p['setor'])}, "
        f"(select id from public.escala_subsetor where setor = {q(p['setor'])} and nome = {q(p['subsetor'])}), "
        f"{q(p['marcacao'])}, {q(p.get('obs'))})" for p in pessoas) + ';\n')
    L.append('insert into public.escala_modelo (colaborador_id, semana, dia, minutos) values')
    vals = []
    for p in pessoas:
        for s, dias in enumerate(p['semanas'], 1):
            if dias is None:
                continue
            for d, t in enumerate(dias, 1):
                vals.append(f"  ((select id from public.escala_colaborador where setor = {q(p['setor'])} and nome = {q(p['nome'] or 'SEM NOME NA PLANILHA')}), {s}, {d}, {MIN_DIA if t else 0})")
    L.append(',\n'.join(vals) + ';\n')
    L.append('commit;')
    return '\n'.join(L) + '\n'


if __name__ == '__main__':
    pessoas = ler(sys.argv[1])
    (RAIZ / 'dados' / 'escala_planilha.json').write_text(json.dumps(pessoas, ensure_ascii=False, indent=1), encoding='utf-8')
    (RAIZ / 'supabase' / 'migrations' / '20261201120100_escala_carga_planilha.sql').write_text(sql(pessoas), encoding='utf-8')
    tpl = (RAIZ / 'portal' / 'prototipo' / 'setores.template.html').read_text(encoding='utf-8')
    dados = json.dumps(pessoas, ensure_ascii=False, separators=(',', ':')).replace('</', '<\\/')
    (RAIZ / 'portal' / 'prototipo' / 'setores.html').write_text(tpl.replace('/*DADOS*/[]', dados), encoding='utf-8')
    c = collections.Counter(p['setor'] for p in pessoas)
    print(dict(c), 'total', len(pessoas), file=sys.stderr)
