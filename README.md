# Portal da Escala 5x2

Portal para controlar a nova escala 5x2 e as mudanças de horário de funcionamento dos setores.
Segue o mesmo padrão do Portal de Compras: Supabase (tabelas fechadas, acesso só por funções `escala_*`)
e uma página HTML única.

## Etapa 1: setores (atual)
Base montada a partir da planilha `Escala_5x2.xlsx` (modelo ilustrativo de 4 semanas, 42h efetivas, 8h24 por dia):

| Setor | Colaboradores | Funciona (5x2) | Horário sugerido |
|---|---:|---|---|
| Produção (10 subsetores) | 75 | seg–sex | 08:00–17:24, intervalo 12–13 |
| Administrativo | 14 | seg–sex | 08:00–17:24, intervalo 12–13 |
| Comercial Online | 20 | seg–sex | seg–qui 08:00–17:24; sex 09:36–20:00 (intervalo 13–15) |
| Loja | 10 | seg–sáb | a confirmar; sábado de 8h24 provisório |
| Logística | 6 | seg–sáb | a confirmar; 3 pessoas por sábado, em alternância |

Detalhes e pendências em [`docs/setores.md`](docs/setores.md).

## Arquivos
| Caminho | O que é |
|---|---|
| `supabase/migrations/20261201120000_escala_setores_v1.sql` | Tabelas (setor, subsetor, funcionamento atual × 5x2, cobertura, parâmetros, colaborador, modelo de 4 semanas) e dados iniciais |
| `supabase/migrations/20261201120100_escala_carga_planilha.sql` | **Gerado**: colaboradores e modelo de 4 semanas da planilha |
| `scripts/importar_planilha.py` | Lê a planilha e gera a carga SQL, `dados/escala_planilha.json` e o protótipo |
| `portal/prototipo/setores.html` | **Gerado**: protótipo da tela de setores, com os dados embutidos (abre direto no navegador) |
| `portal/prototipo/setores.template.html` | Fonte do protótipo |

Reimportar depois de alterar a planilha:

```bash
python3 -I scripts/importar_planilha.py caminho/Escala_5x2.xlsx
```

As migrations ainda **não foram aplicadas** em nenhum projeto Supabase.

## Próximas etapas
1. Fechar as pendências dos setores (horário atual, Loja/Logística, sábados, cobertura mínima).
2. Funções `escala_*` e tela de edição de setores/horários no portal (login por e-mail, como no Compras).
3. Colaboradores: cadastro, admissões, férias e desligamentos.
4. Geração e conferência da escala com datas reais (42h, 2 folgas, cobertura por dia).
