# Anti-cheat Roblox 0.12.1

Pacote de integração para a equipe do RobRush. A entrega contém os fontes Luau sem comentários e este README. O núcleo foi exercitado em uma place de teste. A calibração com as armas, os chassis, o mapa e o personagem do RobRush depende da cópia editável da experiência.

## Instalação

| Pasta | Uso |
| --- | --- |
| `ServerStorage/AntiCheat` | Módulos do núcleo. Importe com os nomes do ZIP em `ServerStorage.AntiCheat`. `.luau` corresponde a `ModuleScript`. |
| `ServerScriptService` | Inicializadores e cenário da bancada. Use como referência para conectar os módulos ao jogo. `.server.luau` corresponde a `Script`. |
| `ServerStorage/UnitTest` | Suíte para uma place privada de desenvolvimento. |
| `Arena` | Scripts de um cenário separado. `.client.luau` corresponde a `LocalScript` e faz a verificação visual da arena. |

1. Em uma cópia privada da experiência, importe o núcleo com a hierarquia acima. Mantenha um único runtime por servidor e compartilhe a mesma instância entre os handlers.
2. Use `AntiCheat.Init.new(config)` no ponto de entrada do servidor. `PilotRuntime.luau` documenta o formato da configuração com os valores da bancada. Preencha `characterMotion`, `vehicleMotion`, armas e permissões conforme os módulos que a experiência usa. Comece com movimento e veículos em observação.
3. Use os handlers reais de personagem, combate, coleta e veículo para chamar o runtime. Os scripts da bancada criam mapa, alvos, ferramentas e carros de teste. O jogo tem o próprio ponto de entrada para essas mecânicas.
4. Guarde as validações, a tabela de sessões e a configuração em código de servidor. Em um RemoteEvent de gameplay, use o `Player` recebido por `OnServerEvent` para identificar o autor. Valide a intenção, a permissão e o estado atual antes de aplicar efeitos. [Segurança da fronteira cliente-servidor](https://create.roblox.com/docs/scripting/security/client-server-boundary)

## Personagem customizado e GUID

### Visual ou rig com Humanoid

Comece com um personagem visualmente customizado que preserve `Player.Character`, `Humanoid`, `Humanoid.RootPart`, o `Animator` e as juntas e os pontos de ligação esperados pela experiência. Para um modelo padrão da place, coloque um `Model` chamado `StarterCharacter` em `StarterPlayer`. Em um fluxo de troca de personagem já implementado pelo jogo, faça o cadastro quando o modelo passar a ser o `Player.Character` atual. Mantenha o nome do Model e os nomes internos que câmera, ferramentas, animações, hitboxes e veículos esperam. O GUID fica na tabela privada do servidor. [StarterPlayer](https://create.roblox.com/docs/reference/engine/classes/StarterPlayer) · [Teste de corpo customizado no Studio](https://create.roblox.com/docs/avatar/character-bodies/test-studio)

### Identidade de conta e de personagem

| Dado | Origem e uso |
| --- | --- |
| `UserId` | Conta Roblox. Use em permissões, histórico persistente, seleção administrativa e moderação. |
| `Player.Name` | Nome de usuário obtido pelo servidor. Use na apresentação e nos diagnósticos. |
| `Player.DisplayName` | Nome de exibição. Pode se repetir entre contas. |
| GUID | Sessão de um modelo ativo. `CharacterSessions` usa `HttpService:GenerateGUID(false)`. Um novo modelo recebe outro GUID. Cadastrar o mesmo modelo novamente retorna o que já existe. |

`runtime.characters:bind(player, character)` devolve `id, changed`. `get(player)` devolve `id, character` somente enquanto a referência é atual. `resolve(id)` devolve `Player, Model` da sessão ativa. `forget(player, expectedCharacter)` remove o vínculo se o modelo esperado for o cadastrado. Na saída, `forget(player)` limpa a sessão atual. O cliente continua vendo os dados que a experiência replica. GUID e nomes de instância servem para organização, enquanto permissões e visibilidade vêm das regras do jogo e dos dados que o servidor entrega. [Player](https://create.roblox.com/docs/reference/engine/classes/Player) · [GenerateGUID](https://create.roblox.com/docs/reference/engine/classes/HttpService#GenerateGUID) · [Replicação e confidencialidade](https://create.roblox.com/docs/scripting/security/access-control)

### Conexão com o ciclo de vida

Adapte este ModuleScript de servidor aos handlers que já existem. Invoque a função retornada uma vez com o runtime criado por `Init.new(config)`. Se o jogo já integra os eventos, acrescente a mesma lógica nesses handlers. Vincule a ferramenta e prepare a munição nos pontos de equipamento do jogo, após o cadastro da sessão.

```luau
local Players = game:GetService("Players")

local function connectCharacterLifecycle(runtime)
    local connections = {}

    local function clearGameplayState(player)
        if runtime.characterObserver then
            runtime.characterObserver:forget(player)
        end
        if runtime.combatService then
            runtime.combatService:forget(player)
        end
        runtime.combat:forget(player.UserId)
    end

    local function attach(player)
        if connections[player] then
            return
        end

        local function bind(character)
            local id, changed = runtime.characters:bind(player, character)
            if id and changed then
                clearGameplayState(player)
                runtime.combat:beginSession(player.UserId, id)
            end
        end

        connections[player] = {
            player.CharacterAdded:Connect(bind),
            player.CharacterRemoving:Connect(function(character)
                if runtime.characters:forget(player, character) then
                    clearGameplayState(player)
                end
            end),
        }

        if player.Character then
            bind(player.Character)
        end
    end

    Players.PlayerAdded:Connect(attach)
    Players.PlayerRemoving:Connect(function(player)
        for _, connection in ipairs(connections[player] or {}) do
            connection:Disconnect()
        end
        connections[player] = nil
        runtime.characters:forget(player)
        clearGameplayState(player)
    end)

    for _, player in ipairs(Players:GetPlayers()) do
        attach(player)
    end
end

return connectCharacterLifecycle
```

### Consulta de nome sem depender do nome do Model

Use em código de servidor que já possui o GUID de uma sessão. Para uma ação administrativa, verifique a permissão do operador e use o `UserId` como destino. Interface de nome, equipe e marcador deve receber apenas o que a regra de visibilidade daquele jogador permite.

```luau
local function getIdentityForSession(runtime, sessionId)
    local player, character = runtime.characters:resolve(sessionId)
    if not player then
        return nil
    end

    return {
        userId = player.UserId,
        username = player.Name,
        displayName = player.DisplayName,
        character = character,
    }
end

return getIdentityForSession
```

### Controlador sem Humanoid

Acrescente um adaptador em `config.captureCharacterMotion` somente se o rig exigir. A assinatura é `capture(player, character, probeDistance)` e deve retornar uma amostra ou `nil`. Preencha:

- `root` com o `BasePart` atual dentro do modelo e `position` com sua posição observada. Calcule `upDot` pela orientação observada.
- `mode` com `ground`, `air`, `seat`, `authorized` ou `uncertain` de acordo com o contexto. Confirme o ocupante do assento no servidor. Autorize impulsos e movimentos especiais no handler que aplica a ação.
- Em `ground`, inclua a referência ao `support` e o `supportFrame` como `CFrame`. Em `air`, só marque `supportAbsent = true` após verificar a geometria do servidor. Quando o contexto for ambíguo, devolva `uncertain` ou deixe a amostra indisponível.

O observador aplica o horário, a sessão e a medição de ping do servidor. O suporte a um rig sem Humanoid exige adaptação adicional dos consumidores. Revise `CombatService`, que usa Humanoid para alvo, raiz e dano, o resolvedor de `PickupService` e a integração de assentos. Antes de trocar o rig completo, valide respawn, câmera, animações, hitboxes, Tools, colisão e entrada e saída do carro.

## Conexões com o gameplay

| Área | Integração a fazer |
| --- | --- |
| Movimento | Inicie `runtime.characterObserver:start()` se o perfil estiver configurado. Registre geometrias com `registerBarrier(part)` para blocos ancorados e colidíveis e `registerTerrainRegion(region)` para Terrain cadastrado. Em um teleporte autorizado, chame `rebase(player, character)` imediatamente após mover o modelo atual. |
| Veículos | Registre `runtime.vehicleObserver:register(model, seat, profile, options)` com `PrimaryPart` e `VehicleSeat` válidos. Inicie o observador e remova o cadastro ao retirar o carro. Calibre rampa, degrau, colisão, capotagem, recuperação e troca de motorista por chassi. Habilite `correction` apenas depois da calibração. |
| Tiros | Amarre o `Tool` e o `Attachment` da boca com `runtime.combatService:bindEquipment(player, weaponId, tool, muzzle)`. Em `fire(player, direction)`, o servidor resolve origem, cadência, munição, obstrução, alvo e dano. Sincronize o carregador com o fluxo autorizado de recarga. |
| Peças e construção | Use `runtime.protect(container, {enforce = true})` em áreas com cadastro obrigatório. Registre as peças legítimas antes de inseri-las no container e inicie a proteção. Em área com construção, ligue o cadastro ao handler de construção autorizado. Se uma peça existir apenas no cliente, o servidor pode observar efeitos físicos replicados, como movimento sem apoio visível, quando presentes. |
| Interações | Use `runtime.createActionGate(routes, globalLimit)` para limitar rotas e aplique validação de distância, disponibilidade e permissão dentro do handler de servidor. No fluxo de coleta, confirme que a mesma recompensa só pode ser concedida uma vez. |
| Moderação | Use `caseDataStore`, `moderationScheduling` e um adaptador de restrição conforme `Init.luau`. Para incidentes confirmados, `moderationScheduler:confirm(userId, incident)` alimenta a fila privada. A progressão é 24 horas, 7 dias, 15 dias e permanente, com aplicação prevista para cinco minutos após a confirmação. Mantenha perdão e zeragem da contagem como operações distintas. |

Os sinais de física sustentam investigação e precisam do contexto do jogo antes de acionar punição. Ping elevado e divergência isolada podem ocorrer por motivos legítimos. Priorize impedir que um pedido inválido produza dano, coleta ou efeitos globais. A calibração inclui lag, geometrias do mapa, travessias legítimas, habilidades, colisões e checkpoints. [Detecção no servidor](https://create.roblox.com/docs/scripting/security/server-side-detection) · [Propriedade de rede](https://create.roblox.com/docs/scripting/security/network-ownership)

## Validação e aceite da integração

- Na cópia de entrega, 49 fontes passaram no compilador Luau. A remoção dos 163 comentários preservou o bytecode original antes da mudança funcional em `CharacterSessions` e seu teste. [Compilador oficial Luau](https://github.com/luau-lang/luau/releases/tag/0.750)
- Os 254 testes passaram no servidor do Roblox Studio. Um respawn com `Player` real confirmou a rotação do GUID, a invalidação da sessão antiga e a preservação da sessão nova diante de uma remoção atrasada.
- Os dois exemplos do README foram executados na bancada com um `StarterCharacter` R15. A caminhada, o salto, o respawn e a consulta de identidade funcionaram. O observador registrou 58 amostras sem ocorrências ou falhas de captura.
- A arena com dois clientes aprovou combate, cadência, coleta concorrente e observação de movimento. Foram 150 amostras de personagem, sem ocorrências, e os 254 testes passaram também no servidor da arena.
- Para reproduzir a suíte, importe `ServerStorage.UnitTest` na cópia de desenvolvimento, inicie Play e execute no contexto Server `require(game.ServerStorage.UnitTest.RunUnitTest)(nil, 5)`. A suíte de Terrain usa uma região temporária que deve estar vazia. Execute-a em uma place privada de teste.
- No RobRush, valide os casos legítimos e os estados anômalos em teste isolado com dois clientes. Confira spawn e respawn, nome de exibição duplicado, troca de modelo, pulo, ragdoll, veículo, túnel, portal, arma, cadência, coleta e rede degradada. Confirme a auditoria e o ciclo de perdão no ambiente de homologação antes de conectar a moderação em produção.
