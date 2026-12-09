#!/usr/bin/env bash
set -euo pipefail
TAG="${1:-latest}"
cd "$(dirname "$0")"
COMPOSE="docker compose"
INC_FILE="./nginx/conf.d/service-url.inc"
HEALTH_PATH="/actuator/health"
echo "========== 배포 시작: tag=${TAG} =========="
# 1. 현재 활성 색 판단
if [ -f "$INC_FILE" ] && grep -q "app-green" "$INC_FILE"; then
CURRENT=green; NEXT=blue; NEXT_PORT=8081
else
CURRENT=blue; NEXT=green; NEXT_PORT=8082
fi
echo "현재 활성: ${CURRENT} -> 새로 띄울 대상: ${NEXT}"
# 첫 배포라면 inc 파일 생성
if [ ! -f "$INC_FILE" ]; then
echo 'set $service_url http://app-blue:8080;' > "$INC_FILE"
fi
# 1-1. Docker Hub 로그인
DOCKERHUB_USERNAME=$(grep '^DOCKERHUB_USERNAME=' .env | cut -d= -f2-)
DOCKERHUB_TOKEN=$(grep '^DOCKERHUB_TOKEN=' .env | cut -d= -f2-)
if [ -n "$DOCKERHUB_USERNAME" ] && [ -n "$DOCKERHUB_TOKEN" ]; then
 echo "$DOCKERHUB_TOKEN" | docker login -u "$DOCKERHUB_USERNAME" --password-stdin > /dev/null 2>&1 \
 && echo "[LOGIN] Docker Hub 로그인 성공" \
 || { echo "[FAIL] Docker Hub 로그인 실패. .env의 토큰을 확인하세요."; exit 1; }
else
 echo "[LOGIN] .env에 토큰이 없어 기존 로그인 정보를 사용합니다."
fi
# 2. 공용 인프라 기동 (이미 떠 있으면 그대로)
$COMPOSE up -d --wait mysql redis nginx
# 3. 새 버전 pull 후 실행
export APP_TAG="$TAG"
$COMPOSE pull "app-${NEXT}"
$COMPOSE up -d --no-deps --force-recreate "app-${NEXT}
# 4. 헬스체크 (3초 간격, 최대 30회 = 90초)
echo "헬스체크: http://127.0.0.1:${NEXT_PORT}${HEALTH_PATH}"
HEALTHY=false
for i in $(seq 1 30); do
if curl -fs "http://127.0.0.1:${NEXT_PORT}${HEALTH_PATH}" | grep -q '"status":"UP"'; then
HEALTHY=true
echo "[OK] app-${NEXT} 정상 (${i}회차)"
break
fi
echo " ...대기 중 (${i}/30)"
sleep 3
done
if [ "$HEALTHY" != true ]; then
echo "[FAIL] app-${NEXT} 헬스체크 실패. 기존 ${CURRENT}가 계속 서비스합니다."
$COMPOSE logs --tail=100 "app-${NEXT}" || true
$COMPOSE stop "app-${NEXT}"
exit 1
fi
# 5. 트래픽 전환
echo "set \$service_url http://app-${NEXT}:8080;" > "$INC_FILE"
$COMPOSE exec -T nginx nginx -t
$COMPOSE exec -T nginx nginx -s reload
echo "[SWITCH] 트래픽 전환: ${CURRENT} -> ${NEXT}"
# 6. 기존 버전 graceful 종료
sleep 5
$COMPOSE stop "app-${CURRENT}"
echo "[STOP] app-${CURRENT} 종료"
# 7. 사용하지 않는 이미지 정리
docker image prune -f
echo "========== 배포 완료: 활성=${NEXT}, tag=${TAG} =========="