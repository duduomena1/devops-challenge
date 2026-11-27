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

```
sudo chown -R 10001:10001 {<Repositorio criado>}
sudo chmod -R u+rwX {<Repositorio criado>}

```
Após isso recrie o container apontando para o repositorio criado:

```
docker rm -f contador-teste

E execute novamente o docker run com -v {<Repositorio criado>}
```

O docker-entrypoint.sh lê /run/secrets/api_token quando o container inicia e exporta seu conteúdo como API_TOKEN, que é a variável lida pela aplicação. O arquivo do segredo não é copiado para a imagem nem passado como argumento de build. Se o arquivo não estiver montado, a aplicação inicia sem token e POST /reset retorna 401.

Para realizar o teste da imagem criada, é necessário criar um token temporario para validação, caso contrário retornará 401. É possivel utilizar esses comandos abaixo para gerar o token e verificar o funcionamento da aplicação:

```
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

```
curl -i http://127.0.0.1:8080/healthz
curl -i http://127.0.0.1:8080/

curl -i -X POST http://127.0.0.1:8080/reset \
  -H 'X-Api-Token: token-de-teste'

curl -i -X POST http://127.0.0.1:8080/reset \
  -H 'X-Api-Token: token-incorreto'
```

O health check e as requisições válidas devem retornar 200; o token incorreto deve retornar 401. Remova o container e o arquivo de token de teste ao terminar:

```
docker rm -f contador-teste
rm -f ./api_token.test
```