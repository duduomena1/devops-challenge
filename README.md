# devops-challenge

## Parte 1 — Imagem Docker

### Escolhas

A imagem usa `python:3.12-slim` como base padrão, por ser uma distribuição enxuta e compatível com a aplicação. A base pode ser substituída por um mirror durante o build, sem alterar o Dockerfile: 

```bash
docker build \
  --build-arg BASE_IMAGE=mirror.exemplo.local/library/python:3.12-slim \
  -t contador:local .

```

Sem BASE_IMAGE, o Docker usa python:3.12-slim.

Por segurança o container roda como o usuário não-root 10001:10001. O diretório /data pertence a esse usuário para permitir a gravação do contador. Ao montar um volume persistente, verifique se as permissões do volume também permitem escrita pelo UID 10001. Caso o repositório criado para ser persistente não tenha as permissões, conceda as permissões abaixo:

```bash
sudo chown -R 10001:10001 {<Repositorio criado>}
sudo chmod -R u+rwX {<Repositorio criado>}

```
Após isso recrie o container apontando para o repositorio criado:

```bash
docker rm -f contador-teste && docker run com -v {<Repositorio criado>}
```

O docker-entrypoint.sh lê /run/secrets/api_token quando o container inicia e exporta seu conteúdo como API_TOKEN, que é a variável lida pela aplicação. O arquivo do segredo não é copiado para a imagem nem passado como argumento de build. Se o arquivo não estiver montado, a aplicação inicia sem token e POST /reset retorna 401.

Para realizar o teste da imagem criada, é necessário criar um token temporario para validação, caso contrário retornará 401. É possivel utilizar esses comandos abaixo para gerar o token e verificar o funcionamento da aplicação:

```bash
printf 'token-de-teste\n' > ./api_token.test
chmod 600 ./api_token.test

docker run -d --name contador-teste \
  -p 8080:8080 \
  -e APP_MESSAGE='Teste local' \
  -e DATA_DIR=/data \
  -v "$PWD/data:/data" \
  -v "$PWD/api_token.test:/run/secrets/api_token:ro" \
  contador:latest
```

Para verificar a integridade da aplicação:

```bash
curl -i http://127.0.0.1:8080/healthz
curl -i http://127.0.0.1:8080/

curl -i -X POST http://127.0.0.1:8080/reset \
  -H 'X-Api-Token: token-de-teste'

curl -i -X POST http://127.0.0.1:8080/reset \
  -H 'X-Api-Token: token-incorreto'
```

O health check e as requisições válidas devem retornar 200; o token incorreto deve retornar 401. Remova o container e o arquivo de token de teste ao terminar:

```bash
docker rm -f contador-teste
rm -f ./api_token.test
```

---

## Parte 2 — CI/CD com GitLab

### Fluxo

O pipeline tem três estágios:

1. **Build:** constrói a imagem Docker e publica no GitLab Container Registry com a tag `$CI_COMMIT_SHA`. Assim, cada imagem fica vinculada ao commit que a gerou.
2. **Homologação:** faz deploy automaticamente quando o pipeline roda na branch `develop`.
3. **Produção:** disponibiliza um deploy manual quando o pipeline é iniciado por uma tag Git.

Os deploys usam `kubectl set image` para atualizar o Deployment `contador` e `kubectl rollout status` para aguardar a conclusão. O Deployment e o container são assumidos como chamados `contador`.

### Configuração no GitLab

Habilite o Container Registry do projeto. O build usa as variáveis predefinidas do GitLab: `CI_REGISTRY`, `CI_REGISTRY_USER`, `CI_REGISTRY_PASSWORD` e `CI_REGISTRY_IMAGE`.

Cadastre estas variáveis em **Settings > CI/CD > Variables**:

| Variável | Uso |
| --- | --- |
| `KUBE_CONFIG_STAGING` | Conteúdo do kubeconfig de homologação |
| `KUBE_CONTEXT_STAGING` | Contexto a selecionar nesse kubeconfig |
| `KUBE_NAMESPACE_STAGING` | Namespace de homologação |
| `KUBE_CONFIG_PRODUCTION` | Conteúdo do kubeconfig de produção |
| `KUBE_CONTEXT_PRODUCTION` | Contexto a selecionar nesse kubeconfig |
| `KUBE_NAMESPACE_PRODUCTION` | Namespace de produção |
| `BASE_IMAGE` | Opcional; imagem Python usada como base, por exemplo a imagem no mirror interno |

Marque os kubeconfigs como variáveis **Masked** e **Protected**, quando aplicável. Restrinja o acesso às variáveis de produção. A `BASE_IMAGE` padrão é `python:3.12-slim`.

### Como executar

Envie um commit para `develop` para disparar build, push e deploy automático em homologação:

```bash
git checkout develop
git add .
git commit -m "Adiciona pipeline GitLab CI"
git push origin develop
```

Para preparar uma versão de produção, crie e envie uma tag. O pipeline fará o build e push da imagem e aguardará o acionamento manual do job de produção:

```bash
git tag v1.0.0
git push origin v1.0.0
```

Na interface do GitLab, abra o pipeline dessa tag e inicie o job deploy_production.

#### Premissas e limites

O runner precisa permitir Docker-in-Docker para o build. O cluster deve estar acessível a partir do runner, e o kubeconfig deve conter o contexto especificado nas variáveis. Os manifests e o Deployment contador precisam existir no namespace de destino antes do deploy.

O job atualiza a imagem do Deployment existente; ele não instala os manifests nem configura secrets do cluster. Esses recursos devem ser preparados separadamente.

---

## Parte 3 — Migração para Kubernetes

O manifesto da aplicação é mantido em um único arquivo (`manifest.yml`) para facilitar a execução do desafio. Ele declara o namespace `contador`, o Secret da API, o Deployment, o PVC, o Service e o Ingress. Em um ambiente maior, os recursos e configurações por ambiente poderiam ser separados ou organizados com Kustomize/Helm.

### Decisões

- **Uma réplica:** o contador grava em arquivo e a aplicação usa `threading.Lock`, que coordena apenas threads do mesmo processo. Uma réplica evita apresentar o arquivo local como se fosse um contador distribuído consistente.
- **PVC `ReadWriteOnce` de 500 Mi:** o volume persiste `/data` quando o Pod é recriado. O tamanho deve corresponder ao PVC já criado; alterar PVC existente depende de suporte de expansão da `StorageClass` e não é possível reduzi-lo.
- **Escala horizontal e NFS:** para vários Pods montarem o mesmo volume com escrita, o backend precisa suportar `ReadWriteMany` (RWX). Em um cluster k0s on-premise, uma opção é um servidor NFS acessível por todos os nós, com provisionador/StorageClass NFS que ofereça RWX. O PVC sozinho não instala nem fornece NFS. Mesmo com NFS, a aplicação atual não coordena gravações entre Pods; para um contador correto sob concorrência, é preciso adicionar locking distribuído ou usar um banco de dados.
- **Secret como arquivo:** `contador-api-token` é montado em `/run/secrets/api_token`; o entrypoint lê o arquivo e exporta `API_TOKEN` somente ao iniciar o processo. O manifesto recebe o valor por variável durante a aplicação e não declara o token como variável de ambiente do container. O valor real não deve ser versionado.
- **Sem token automático da ServiceAccount:** `automountServiceAccountToken: false` evita montar credenciais de API do Kubernetes que esta aplicação não utiliza. O Secret da aplicação continua montado separadamente em `/run/secrets`.
- **Segurança do container:** o processo roda como UID/GID 10001, sem elevação de privilégios e sem capabilities adicionais. `fsGroup: 10001` solicita acesso ao volume para esse grupo; o comportamento final depende do driver de armazenamento.
- **Health checks:** startup, readiness e liveness usam `/healthz`, endpoint implementado pela aplicação.
- **Rede e TLS:** o Service `ClusterIP` expõe a aplicação internamente. O Ingress encaminha `contador.exemplo.local` por HTTPS e referencia o Secret TLS `contador-tls`.
- **Recursos e atualização:** requests/limits de CPU e memória reproduzem limites aproximados da stack. O Deployment usa atualização gradual; com PVC `ReadWriteOnce`, o rollout pode depender da capacidade do provisionador de montar o volume durante a substituição do Pod. Se ficar pendente, considerar estratégia `Recreate` (com breve indisponibilidade) ou um backend apropriado à estratégia de rollout.

### Executar no Minikube

Pré-requisitos: Docker, `kubectl`, Minikube, `envsubst` e uma imagem local compatível com a arquitetura do cluster.

```bash
minikube start
minikube addons enable ingress
minikube image load contador:minikube
```

Crie o Secret TLS local para o Ingress. O certificado autoassinado é apenas para teste:

```bash
openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
  -keyout tls.key -out tls.crt \
  -subj "/CN=contador.exemplo.local" \
  -addext "subjectAltName=DNS:contador.exemplo.local"

kubectl create secret tls contador-tls -n contador \
  --cert=tls.crt --key=tls.key
```

Defina um token de teste e aplique o manifesto. `envsubst` substitui `${API_TOKEN}`; `kubectl apply` não faz essa interpolação sozinho:

```bash
export API_TOKEN='token-local-de-teste'
envsubst < manifest.yml | kubectl apply -f -
unset API_TOKEN
```

O manifesto cria o namespace `contador`, mas o Secret TLS precisa existir nesse namespace antes de o Ingress servir HTTPS. Se o manifesto também declarar o Secret da API com `stringData`, aplique-o com o comando acima. Não salve o token real no arquivo.

Espere pelo PVC e pelo Deployment e confira os recursos:

```bash
kubectl get pvc,pods,svc,ingress -n contador
kubectl rollout status deployment/contador -n contador
kubectl describe pod -n contador -l app=contador
```

Configure `contador.exemplo.local` para apontar ao endereço do Cluster. Em ambiente linux obtenha o IP e adicione uma entrada ao `/etc/hosts`:

```text
<IP_DO_Cluster> contador.exemplo.local
```

Teste saúde, visita e reset autenticado:

```bash
curl -k https://contador.exemplo.local/healthz
curl -k https://contador.exemplo.local/
curl -k -X POST https://contador.exemplo.local/reset \
  -H 'X-Api-Token: token-local-de-teste'
```

`-k` aceita o certificado autoassinado no teste. Em produção, use certificado de uma autoridade confiável e injete o Secret por um gerenciador de segredos adequado.

### Limitações e riscos

Esta configuração demonstra um Pod com dados persistentes, não alta disponibilidade do contador. O PVC depende da StorageClass e da política de retenção do volume. A perda do backend ou uma remoção indevida do PVC pode causar perda de dados. O Ingress requer controlador instalado e o Secret TLS correto. O Secret Kubernetes, por si só, não cifra o valor no repositório Git nem substitui controle de acesso e criptografia em repouso no cluster.

Antes de migrar dezenas de serviços, validar storage e backup/restauração, certificados, DNS, políticas de rede, limites e requests, probes, rollout/rollback, gestão de secrets, observabilidade e compatibilidade entre a semântica do Swarm e os controladores Kubernetes. A estratégia deve ser testada serviço a serviço, incluindo falhas e recuperação.

### Estado do teste

O procedimento acima descreve a execução pretendida em Minikube. O ambiente usado para preparar este repositório não tinha Minikube nem daemon Docker disponíveis, então a aplicação e o Ingress não foram verificados aqui. Registrar nesta seção a saída real dos comandos após o teste local.



![Recursos p1](/dist/image.png)
![Recursos p2](/dist/image-1.png)

Testes de funcionalidades do APP:

![healtz route e contagem](/dist/image-2.png)

![Teste de Reset autenticado](/dist/image-3.png)

![Gerando nova contagem e testando reset sem autenticação](/dist/image-4.png)

---

Parte 4 — Preparação de nós Ubuntu com Ansible

O playbook em `ansible/playbook.yml` prepara Ubuntu 22.04/24.04 como **worker k0s**. O k0s fornece o runtime containerd integrado; não instalamos Docker no nó. O playbook instala pacotes de rede necessários, configura `overlay`/`br_netfilter` e encaminhamento IP, cria usuário de operação com chave SSH e sudo, desabilita login SSH por senha e root, instala o binário k0s e habilita `k0sworker`.

### Decisões e segurança

- O usuário de operação usa chaves públicas autorizadas; nenhuma chave privada deve ser armazenada no repositório. O exemplo de inventário usa um IP de documentação e deve ser substituído.
- O usuário é incluído no grupo `sudo`, mas o playbook não configura `NOPASSWD`: a elevação exige senha. Isso reduz o impacto de uma sessão SSH comprometida; o Ansible solicita a senha interativamente com `-K`/`--ask-become-pass`.
- `PasswordAuthentication`, `KbdInteractiveAuthentication` e `PermitRootLogin` são desabilitados via drop-in do OpenSSH.
- A versão do k0s é fixada em `group_vars/all.yml.example` para builds reproduzíveis; atualizações devem ser planejadas e testadas.
- `serial: 1` limita cada execução a um nó por vez. Ainda assim, o procedimento operacional começa com o grupo canário e só depois inclui os demais nós.
- O token de join do k0s é segredo. Armazene `vault_k0s_token` em Ansible Vault ou mecanismo equivalente, nunca em texto claro versionado.

### Preparar inventário e variáveis

Copie os exemplos e ajuste o host, usuário SSH e chave pública:

```bash
cp ansible/inventory.ini.example ansible/inventory.ini
mkdir -p ansible/group_vars
cp ansible/group_vars/all.yml.example ansible/group_vars/all.yml
```

Em `ansible/inventory.ini`, use o endereço real do primeiro nó. Em `ansible/group_vars/all.yml`, troque o placeholder pela chave pública SSH. Crie um arquivo Vault para o token do cluster:

```bash
ansible-vault create ansible/group_vars/vault.yml
```

Inclua nele `vault_k0s_token: "<token de join emitido pelo controller k0s>"` e adicione ao arquivo `all.yml` a referência `k0s_token: "{{ vault_k0s_token }}"`, caso ainda não esteja. Não registre o token em shell history.

Instale as coleções necessárias no controlador Ansible:

```bash
ansible-galaxy collection install ansible.posix community.general
```

### Aplicação gradual: um nó primeiro

Valide conectividade e privilégios no canário:

```bash
ansible -i ansible/inventory.ini canary -m ansible.builtin.ping
ansible -i ansible/inventory.ini canary -b -m ansible.builtin.command -a 'id'
```

Faça primeiro um dry-run e revise as mudanças:

```bash
ansible-playbook -i ansible/inventory.ini ansible/playbook.yml \
  --limit canary --check --diff --ask-vault-pass --ask-become-pass
```

Depois aplique somente no canário:

```bash
ansible-playbook -i ansible/inventory.ini ansible/playbook.yml \
  --limit canary --ask-vault-pass --ask-become-pass
```

Verifique acesso SSH com a nova conta, sudo, política SSH e serviço:

```bash
ssh operador@<ip-do-no> 'sudo id; sudo systemctl is-active k0sworker; sudo systemctl is-enabled k0sworker'
ssh operador@<ip-do-no> 'sudo sshd -T | grep -E "^(passwordauthentication|kbdinteractiveauthentication|permitrootlogin)"'
```

Confirme também que o worker entrou no cluster pelo controller k0s (`k0s kubectl get nodes`) e está `Ready`. Só depois da validação, adicione os demais hosts ao grupo `k0s_nodes` e execute sem `--limit`; o playbook continua aplicando um host por vez por causa de `serial: 1`:

```bash
ansible-playbook -i ansible/inventory.ini ansible/playbook.yml \\
  --ask-vault-pass --ask-become-pass
```

### Idempotência e teste


### Idempotência e teste

O playbook usa módulos declarativos para pacotes, usuário, chaves, arquivos, módulos, sysctl e serviço. Pode ser executado novamente para convergir a configuração. O script de instalação só cria a unidade `k0sworker` quando ainda não está habilitada; depois garante o serviço ativo.

Este playbook foi preparado, mas **não foi executado**. Houve a tentativa de usar um container Ubuntu como alvo, porém o teste não avançou da conexão SSH: o container rejeitou a autenticação configurada e o WSL não tinha `sshpass`, necessário para a conexão Ansible por senha. Não prosseguimos com essa configuração porque um container comum também não representa adequadamente um host Ubuntu para validar todo o playbook: o k0s worker depende de systemd, módulos do kernel, cgroups e recursos de rede do host. Assim, mesmo superando o SSH, o teste não comprovaria a instalação e operação do nó como em uma VM. O teste adequado é em uma VM descartável Ubuntu 22.04/24.04; O modo `--check` também não simula integralmente mudanças de serviço, download ou join do k0s. A instalação baixa o binário do GitHub Releases, portanto nós sem saída direta precisam de proxy/mirror configurado para Ansible ou de distribuição interna do binário.