FROM node:24-bookworm-slim
ARG BUILD_ARCH
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
RUN apt-get update && apt-get install -y --no-install-recommends python3 python3-yaml python3-flask ca-certificates curl unzip lua5.3 && rm -rf /var/lib/apt/lists/*
RUN npm install -g @smartthings/cli@3.0.1 && smartthings --version
RUN mkdir -p /opt/st && curl --fail --location --retry 3 https://codeload.github.com/cleverk2000-code/ST/zip/50a3a44c603a2e060ccc3540e3e3e4757d6b9fd2 -o /tmp/st.zip && unzip -q /tmp/st.zip -d /tmp/st-src && cp -a /tmp/st-src/ST-50a3a44c603a2e060ccc3540e3e3e4757d6b9fd2/direct /tmp/st-src/ST-50a3a44c603a2e060ccc3540e3e3e4757d6b9fd2/universal /opt/st/ && rm -rf /tmp/st.zip /tmp/st-src
COPY patch_cli_oauth.py /opt/patch_cli_oauth.py
RUN python3 /opt/patch_cli_oauth.py "$(npm root -g)/@smartthings/cli/dist/src/lib/login-authenticator.js" && node --check "$(npm root -g)/@smartthings/cli/dist/src/lib/login-authenticator.js"
COPY oauth.py /opt/oauth.py
COPY manager.py /opt/manager.py
COPY webapp.py /opt/webapp.py
WORKDIR /opt
EXPOSE 8099
CMD ["python3","/opt/webapp.py"]
