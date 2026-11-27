#!/usr/bin/env bash
# Teste automático do Gerenciador de Tarefas com Docker Compose.
# Uso (no Git Bash, dentro da pasta do projeto, com os containers no ar):
#   bash testar.sh
# Atenção: o teste de persistência executa "docker compose down" e "up -d".
# Os dados ficam no volume; a tarefa de teste é apagada no final.

cd "$(dirname "$0")" || exit 1
export MSYS_NO_PATHCONV=1

URL="http://localhost:3000"
REDE="gerenciador-tarefas_rede-tarefas"
VOLUME="gerenciador-tarefas_dados-tarefas"
TITULO="Teste automatico $(date +%s)"

PASSOU=0
FALHOU=0
ok()     { echo "  [OK]     $1"; PASSOU=$((PASSOU + 1)); }
falhou() { echo "  [FALHOU] $1"; FALHOU=$((FALHOU + 1)); }
checar() { if eval "$2" >/dev/null 2>&1; then ok "$1"; else falhou "$1"; fi; }

esperar_app() {
  for _ in $(seq 1 30); do
    curl -s "$URL/api/health" | grep -q '"status":"ok"' && return 0
    sleep 2
  done
  return 1
}

echo "== Pré-requisitos"
if ! docker info >/dev/null 2>&1; then
  echo "  O Docker não respondeu. Abra o Docker Desktop, espere 'Engine running' e rode de novo."
  exit 1
fi
if ! esperar_app; then
  echo "  O app não respondeu em $URL. Suba antes com: docker compose up -d --build"
  exit 1
fi
ok "Docker respondendo e app no ar"

echo "== Infraestrutura"
ESTADO=$(docker compose ps --format '{{.Service}} {{.State}} {{.Health}}')
checar "Container do app rodando"               "echo \"\$ESTADO\" | grep -q '^app running'"
checar "Container do banco rodando e healthy"   "echo \"\$ESTADO\" | grep -q '^db running healthy'"
checar "Rede bridge com app e banco"            "docker network inspect $REDE --format '{{.Driver}} {{range .Containers}}{{.Name}} {{end}}' | grep -q 'bridge.*tarefas-app' && docker network inspect $REDE --format '{{range .Containers}}{{.Name}} {{end}}' | grep -q 'tarefas-db'"
checar "Volume persistente existe"              "docker volume inspect $VOLUME"
checar "Banco sem porta publicada no host"      "[ -z \"\$(docker port tarefas-db)\" ]"
checar "App resolve o nome 'db' pela rede"      "docker compose exec -T app node -e \"require('dns').lookup('db',e=>process.exit(e?1:0))\""
checar "Tabela 'tarefas' criada pelo init.sql"  "docker compose exec -T db psql -U appuser -d laboratorio -tAc 'SELECT count(*) FROM tarefas'"

echo "== CRUD pela API"
CORPO="{\"titulo\":\"$TITULO\",\"responsavel\":\"Script de teste\",\"prazo\":\"2026-12-31\",\"status\":\"Pendente\"}"
CRIADA=$(curl -s -X POST "$URL/api/itens" -H 'Content-Type: application/json' -d "$CORPO")
ID=$(echo "$CRIADA" | grep -o '"id":[0-9]*' | head -1 | cut -d: -f2)
if [ -n "$ID" ]; then ok "Cadastrar tarefa (id $ID)"; else falhou "Cadastrar tarefa (resposta: $CRIADA)"; fi
checar "Listar mostra a tarefa nova"            "curl -s $URL/api/itens | grep -q \"$TITULO\""
CORPO_EDIT="${CORPO/Pendente/Concluída}"
checar "Marcar como Concluída (editar)"         "curl -s -X PUT $URL/api/itens/$ID -H 'Content-Type: application/json' -d '$CORPO_EDIT' | grep -q 'Concluída'"
checar "Recusar status inválido (HTTP 400)"     "[ \"\$(curl -s -o /dev/null -w '%{http_code}' -X POST $URL/api/itens -H 'Content-Type: application/json' -d '{\"titulo\":\"x\",\"responsavel\":\"y\",\"prazo\":\"2026-12-31\",\"status\":\"Talvez\"}')\" = 400 ]"
checar "Tarefa gravada no PostgreSQL"           "docker compose exec -T db psql -U appuser -d laboratorio -tAc \"SELECT status FROM tarefas WHERE id=$ID\" | grep -q 'Concluída'"

echo "== Persistência (docker compose down + up -d)"
docker compose down >/dev/null 2>&1
checar "Containers removidos pelo down"         "[ -z \"\$(docker compose ps -q)\" ]"
checar "Volume continua existindo após o down"  "docker volume inspect $VOLUME"
docker compose up -d >/dev/null 2>&1
if esperar_app; then ok "App voltou depois do up -d"; else falhou "App voltou depois do up -d"; fi
checar "Tarefa continua lá, ainda Concluída"    "curl -s $URL/api/itens | grep -o \"$TITULO[^}]*\" | grep -q 'Concluída'"

echo "== Limpeza"
checar "Excluir a tarefa de teste (HTTP 204)"   "[ \"\$(curl -s -o /dev/null -w '%{http_code}' -X DELETE $URL/api/itens/$ID)\" = 204 ]"
checar "Tarefa de teste não aparece mais"       "! curl -s $URL/api/itens | grep -q \"$TITULO\""

echo
echo "Resultado: $PASSOU passaram, $FALHOU falharam."
[ "$FALHOU" -eq 0 ]
