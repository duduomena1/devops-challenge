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