# =============================================================
# Python + React 기반 AI Agent 앱의 Dockerfile
# -------------------------------------------------------------
# 이 파일은 백엔드(Python)와 프론트엔드(React)를 하나의 컨테이너 이미지로 빌드합니다.
# Azure Container Apps에서 실행하기 위해 최적화되어 있습니다.
# =============================================================

# 최신 Dockerfile 문법 사용 선언 (빌드 최적화 및 최신 기능 활용)
# syntax=docker/dockerfile:1

# 1. 베이스 이미지 선택
# Python 3.13.9 버전의 슬림 버전(slim-bookworm)을 사용하여 이미지 크기를 최소화하고 보안을 강화합니다.
FROM python:3.13.9-slim-bookworm

# 2. 작업 디렉토리 설정
# 컨테이너 내부의 작업 경로를 /code로 설정합니다.
WORKDIR /code

# 3. 소스 코드 복사
# 현재 디렉토리의 모든 파일(백엔드 및 프론트엔드 소스)을 컨테이너의 /code로 복사합니다.
COPY . .

# 4. pip 업그레이드
# 보안 취약점(GHSA-4xh5-x5gv-qwph) 해결을 위해 pip를 25.3 이상 버전으로 업그레이드합니다.
# --no-cache-dir 옵션으로 캐시를 저장하지 않아 이미지 크기를 줄입니다.
RUN pip install --no-cache-dir --upgrade pip>=25.3

# 5. 백엔드 의존성 설치
# requirements.txt에 정의된 Python 라이브러리들을 설치합니다.
RUN pip install --no-cache-dir --upgrade -r requirements.txt

# 6. Node.js 및 pnpm 설치 (프론트엔드 빌드 환경 구성)
# - Node.js 22.x 버전을 설치합니다.
# - 패키지 매니저로 pnpm 10.6.0 버전을 글로벌로 설치합니다.
RUN apt-get update \
    && apt-get install -y curl \
    && curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
    && apt-get install -y nodejs \
    && npm install -g pnpm@10.6.0 \
    && node --version \
    && pnpm --version

# 7. React 프론트엔드 빌드
# - 프론트엔드 디렉토리로 이동하여 의존성을 설치하고 빌드합니다.
# - 빌드 후 node_modules와 pnpm 캐시를 삭제하여 최종 이미지 크기를 줄입니다.
WORKDIR /code/frontend
RUN pnpm install --frozen-lockfile=false \
    && pnpm build \
    && rm -rf node_modules \
    && rm -rf /root/.local/share/pnpm \
    && rm -rf /root/.pnpm-store

# 8. 불필요한 패키지 제거
# Kerberos 관련 라이브러리 등 런타임에 필요 없는 패키지를 제거하여 보안을 강화하고 용량을 줄입니다.
RUN apt-get purge -y krb5-user libkrb5-3 libkrb5support0 libgssapi-krb5-2

# 9. 백엔드 디렉토리로 복귀
# 프론트엔드 빌드가 끝났으므로 다시 루트 작업 디렉토리로 돌아옵니다.
WORKDIR /code

# 10. 포트 노출
# API 서버가 사용할 포트(50505)를 명시합니다.
EXPOSE 50505

# 11. 컨테이너 실행 명령
# Gunicorn WSGI 서버를 사용하여 Flask/FastAPI 애플리케이션(api.main:create_app)을 실행합니다.
CMD ["gunicorn", "api.main:create_app"]