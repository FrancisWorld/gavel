# Gavel

[English](README.md)

[![ci](https://github.com/FrancisWorld/gavel/actions/workflows/ci.yml/badge.svg)](https://github.com/FrancisWorld/gavel/actions/workflows/ci.yml)
[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Plataforma de leilões em tempo real com Elixir e Phoenix LiveView: um processo supervisionado por leilão, lances com valor máximo (proxy), extensão anti-snipe, preço de reserva e um log de lances append-only no Postgres, a partir do qual o processo se reconstrói depois de uma falha.

## Por que isto é interessante

Um leilão é um problema de concorrência pequeno e chato. Muita gente dá lance no mesmo instante, as regras dependem da ordem (quem deu o lance primeiro ganha o empate), o relógio se mexe (um lance tardio estende o fim), a resposta precisa chegar a todas as telas na hora e uma falha nunca pode perder nem duplicar um lance. O Gavel resolve isso do jeito OTP:

- **Um processo é dono de um leilão.** Os lances são serializados pela caixa de mensagens do processo: sem locks, sem corridas de ler-modificar-escrever, e leilões diferentes não competem entre si.
- **O banco é a fonte da verdade; o processo é um cache.** O lance é gravado no Postgres antes de o estado em memória avançar e antes de o chamador receber resposta. Se o processo morrer em qualquer ponto, o supervisor o reinicia, ele reexecuta o log pelas mesmas regras puras e chega ao mesmo estado.
- **As regras são um módulo puro** (`Gavel.Auctions.Engine`): sem relógio, sem banco, sem processos. Isso permite testes de propriedade e torna o replay do log determinístico.

```mermaid
flowchart LR
  subgraph Navegador
    LV[LiveView<br/>Show / Index / New]
  end
  subgraph BEAM
    LV -- place_bid --> CTX[Gavel.Auctions]
    CTX -- GenServer.call --> SRV
    REG[(Registry<br/>id -> pid)] -.- SRV
    subgraph DynamicSupervisor
      SRV[Auctions.Server<br/>um por leilão aberto]
    end
    SRV -- regras puras --> ENG[Engine]
    SRV -- broadcast --> PS[[PubSub]]
    PS --> LV
    PRES[Presence] --- LV
    REC[Recovery] -- inicia leilões abertos no boot --> DynamicSupervisor
    SRV -- telemetry --> TEL[Métricas]
  end
  SRV -- "grava lance + projeção (uma transação)" --> PG[(PostgreSQL<br/>auctions, bids append-only)]
  SRV -. replay ao (re)iniciar .-> PG
```

## Regras implementadas

| Regra | Comportamento |
| --- | --- |
| Lance proxy | Você envia um *máximo*. O preço visível sobe só o necessário para ficar à frente do segundo colocado. Quem passa o máximo do líder lidera por `min(max_novo, max_lider + incremento)`; quem fica igual ou abaixo é superado e empurra o preço para `min(max_lider, max_novo + incremento)`. Máximos iguais: vence o lance mais antigo. |
| Aumentar | O líder pode aumentar (nunca reduzir) o próprio máximo; o preço não muda. |
| Reserva | Oculta. Os participantes veem "reserva atingida / não atingida". Quando o máximo do líder alcança a reserva, o preço sobe até ela. Encerrar abaixo dela termina o leilão sem venda. |
| Anti-snipe | Um lance dentro de `snipe_window` segundos do fim move o fim para `agora + extensão` (nunca para antes). |
| Dinheiro | Centavos inteiros em todo lugar (Elixir, `bigint`, CHECK constraints). Floats são recusados. |
| Idempotência | Cada formulário leva uma chave; reenvio (duplo clique, reconexão, reenvio após falha) é confirmado, nunca aplicado duas vezes. |
| Identidade | Entrar cria um participante no servidor; o UUID fica no cookie de sessão assinado. Não existe id de usuário vindo do cliente. O vendedor não pode dar lance no próprio leilão. |

Exemplo, direto do engine (preço inicial $10,00, reserva $30,00, incremento $1,00, janela e extensão de 2 minutos, duração de 1 hora):

```
Ana bids max $25.00 -> leading, leader Ana, price $10.00
Ben bids max $15.00 -> outbid, leader Ana, price $16.00
Ben bids max $35.00 -> leading, leader Ben, price $30.00
Ana bids max $35.00 -> outbid, leader Ben, price $35.00
Cy bids max $90.00 -> leading, leader Cy, price $36.00, end extended to +3705s
```

## Início rápido

Docker (o que eu executei: build, `up --wait`, health check, criar um leilão, reiniciar o container e ver a recuperação):

```sh
echo "SECRET_KEY_BASE=$(openssl rand -base64 64 | tr -d '\n')" > .env
docker compose up --build        # http://localhost:4000
curl localhost:4000/health       # {"status":"ok","running_auctions":0}
```

Após `docker compose restart app` o log mostra `recovered 1/1 open auctions`: o processo do leilão aberto foi reconstruído a partir do Postgres e o timer de encerramento foi rearmado.

Desenvolvimento local (Elixir 1.20, OTP 29, PostgreSQL 16):

```sh
mix setup
mix run priv/repo/seeds.exs
mix phx.server             # http://localhost:4000
```

O banco é configurado por `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASSWORD` (padrões: localhost, 5432, postgres, postgres).

## Arquitetura

| Módulo | Responsabilidade |
| --- | --- |
| `Gavel.Auctions.Engine` | Regras puras: lances, anti-snipe, reserva, encerramento, replay. |
| `Gavel.Auctions.Server` | GenServer por leilão: tempo (timer de encerramento), ordem de persistência, difusão. |
| `Gavel.Auctions.Store` | Grava no log e atualiza a projeção numa transação; reconstrói o estado. |
| `Gavel.Auctions.Runtime` / `Supervisor` / `Recovery` | Registry + DynamicSupervisor (`rest_for_one`) e uma tarefa de boot que reinicia todo leilão aberto. |
| `Gavel.Auctions` | Única API usada pela camada web. |
| `Gavel.Auctions.Snapshot` / `Entry` | Projeções públicas: nunca contêm o lance máximo nem o valor da reserva. |
| `GavelWeb.AuctionLive.*` | LiveViews de lista, leilão e "vender". Presence mostra quem está assistindo. |
| `GavelWeb.BidderAuth` | Identidade por sessão assinada e proteção contra open redirect em `return_to`. |
| `Gavel.Auctions.Telemetry` | Eventos `[:gavel, :auction, ...]` e medidor de leilões ativos, ligados às métricas (LiveDashboard em dev em `/dev/dashboard`). |

## Decisões e trade-offs

- **Persistir, depois avançar.** O servidor calcula o novo estado, grava, e só então o adota e responde. Se a gravação falhar, nada muda e nenhum número de sequência é gasto. O custo é uma ida ao Postgres no caminho do lance.
- **Log mais projeção.** `bids` é a fonte da verdade append-only (um trigger recusa UPDATE, DELETE e TRUNCATE). As colunas `current_price/leader_id/ends_at/bid_count` de `auctions` são atualizadas na mesma transação só para tornar as listagens baratas; os testes verificam que a projeção é igual a um replay novo.
- **O replay reexecuta as regras** em vez de confiar em resultados gravados. Uma mudança futura de regra precisa continuar compatível com logs antigos, ou os logs precisariam de versão. Um log que não pode ser reexecutado para o processo (e emite `unrecoverable`) em vez de entrar em loop de falhas.
- **Log sem lacunas, verificado duas vezes.** Um trigger exige que cada lance novo seja `max(seq) + 1` do leilão, e o replay falha (o processo se recusa a iniciar e emite `unrecoverable`) se o `seq` gravado não for exatamente o próximo, em vez de renumerar linhas.
- **Chaves de idempotência são por participante** (`leilão, participante, chave` no engine e no índice único) e devem casar com `[A-Za-z0-9_-]{1,64}`; qualquer outra coisa vira `:invalid_key` e nunca chega ao processo nem ao banco.
- **Escritores defasados.** `(auction_id, seq)` é único. Se algo gravou por fora, o processo responde `:log_conflict`, para de forma anormal e é reconstruído.
- **Aumentar o próprio máximo não move o preço.** Segue o comportamento comum de marketplaces, mas faz o preço depender do histórico; os testes de propriedade modelam isso explicitamente.
- **As chaves de idempotência ficam na memória do processo** (reconstruídas do log) com um índice único como garantia final.
- **Nó único.** Registry e Presence são locais; vários nós exigiriam um registro distribuído.

## Testes

`mix test --cover`: 156 testes (2 doctests, 9 propriedades com StreamData, o restante ExUnit), cerca de 8 s num laptop Apple Silicon com 8 GB, cobertura total de 93% (engine 98%, server 95%).

- **Propriedades**: sequências aleatórias de lances contra um modelo independente em forma fechada (líder, preço monotônico e limitado pelo máximo, fim só avança, sequência sem lacunas, replay igual ao estado vivo, lance aceito exatamente quando atinge o mínimo anunciado, venda só com reserva atingida).
- **Postgres e processos reais**: 40 participantes simultâneos num log sem lacunas; empate de máximos disputado; a mesma chave enviada 10 vezes ao mesmo tempo; matar o processo no meio de lances concorrentes com clientes reenviando (nenhum lance perdido ou duplicado); igualdade de estado após falha; conflito de escritor defasado; log não reexecutável; encerramento com venda, sem venda e sem lances; rearme do timer anti-snipe.
- **Garantias do banco**: trigger append-only, constraints, chaves estrangeiras.
- **Web**: LiveView (atualização entre sessões, aviso de superado, presença, envio duplicado, eventos forjados) e identidade (cookie forjado, ids falsos, parâmetros, open redirect, rotação de sessão).

## Limitações

- Somente um nó; a presença não é persistida.
- Lances não são vinculantes e não há pagamentos. Participantes têm apenas nome de exibição, sem senha ou e-mail (identidade por sessão do navegador).
- Sem administração, cancelamento ou edição pelo vendedor. Duração máxima de 7 dias.
- Nenhum benchmark de carga ou latência foi executado.
- A interface foi verificada por testes de LiveView e requisições HTTP; não fiz auditoria multi-navegador nem com leitor de tela. O design usa landmarks semânticos, campos rotulados, regiões `aria-live`, link de pular conteúdo, foco visível e suporte a movimento reduzido.

## Licença

MIT, veja [LICENSE](LICENSE).

---

Built by [Chico Oliveira](https://github.com/FrancisWorld)
