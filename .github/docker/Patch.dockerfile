# syntax=docker/dockerfile:1.4
# Patched rtlscout image for internal (proxy-limited) networks.
#
# Base: the public GHCR slim image (full OSS EDA toolchain + the pyenv_eda venv with
# cocotb/numpy/pandas/pyarrow/pyyaml/pytest/tqdm/matplotlib).
#
# What this image does NOT contain (installed at runtime by post_create.sh):
#   - spire-hdl, tech_eval          (editable installs of deps/)
#   - openai, anthropic, dotenv, amaranth   (top-level requirements.txt)
#   - aigverse, pyosys              (transitive deps of spire-hdl)
# Those need PyPI access, which the internal proxy often blocks. This Dockerfile
# bakes them in at BUILD time (the GHA runner has full internet), so that on the
# internal host post_create.sh becomes a no-op and container start needs ZERO network.
#
# The editable (-e) installs write .pth files pointing at /workspaces/rtl_scout/deps/.../src.
# At runtime start_container.sh / the devcontainer bind-mount the host repo over exactly
# that path, so the .pth links resolve to the live bind-mounted source — byte-for-byte the
# same live-edit behaviour as a runtime editable install. Keeping a copy of deps/ in the
# image also makes it self-contained (imports work even with no bind mount, e.g. ad-hoc runs).

FROM ghcr.io/huawei-csl/rtlscout:slim

# ---------------- internal-network patch layers (unchanged from the original) ----------------
USER root
RUN apt update && apt install python3-pip git vim tmux openssh-client -y

# 1. Point Ubuntu APT sources at the Huawei internal mirror (Ubuntu 24.04+ and older).
RUN if [ -f /etc/apt/sources.list.d/ubuntu.sources ]; then \
      sed -i "s@http://.*archive.ubuntu.com@http://mirrors.tools.huawei.com@g" /etc/apt/sources.list.d/ubuntu.sources && \
      sed -i "s@http://.*security.ubuntu.com@http://mirrors.tools.huawei.com@g" /etc/apt/sources.list.d/ubuntu.sources; \
    fi && \
    if [ -f /etc/apt/sources.list ]; then \
      sed -i "s@http://.*archive.ubuntu.com@http://mirrors.tools.huawei.com@g" /etc/apt/sources.list && \
      sed -i "s@http://.*security.ubuntu.com@http://mirrors.tools.huawei.com@g" /etc/apt/sources.list; \
    fi

# 2. Global pip Huawei internal mirror.
RUN pip3 config --global set global.index http://mirrors.tools.huawei.com/pypi && \
    pip3 config --global set global.index-url http://mirrors.tools.huawei.com/pypi/simple && \
    pip3 config --global set global.trusted-host mirrors.tools.huawei.com

# 3. Global .gitconfig for the internal network (applies to every user via --system).
RUN git config --system http.sslVerify false && \
    git config --system http.proxy http://dvcmodel-10.hisilicon.com:3128 && \
    git config --system http.postbuffer 1000000000 && \
    git config --system https.proxy http://dvcmodel-10.hisilicon.com:3128 && \
    git config --system url."http://github.com/".insteadof "git@github.com:"

# 4. User identity.
RUN git config --system user.email "steve.lam@huawei.com" && \
    git config --system user.name "slam"

# 5. uv should use the internal mirror for any in-container use on the internal network.
ENV UV_INDEX_URL="http://mirrors.tools.huawei.com/pypi/simple"
ENV UV_INSECURE_HTTP=true

# ---------------- bake the runtime pip installs into the image ----------------
# Runs on the BUILDER (GHA has full internet). Each uv command overrides UV_INDEX_URL back
# to public PyPI, because the internal mirror in step 5 is unreachable from the GHA runner.
# `--python` targets the pyenv_eda venv explicitly, so this works regardless of shell or
# whether the venv is "activated".
USER vscode
WORKDIR /workspaces/rtl_scout
COPY --chown=vscode:vscode requirements.txt ./requirements.txt
COPY --chown=vscode:vscode deps/spire-hdl ./deps/spire-hdl
COPY --chown=vscode:vscode deps/tech_eval ./deps/tech_eval
RUN UV_INDEX_URL=https://pypi.org/simple UV_INSECURE_HTTP=false \
      uv pip install --python /home/vscode/pyenv_eda/bin/python \
        -e deps/spire-hdl \
        -e deps/tech_eval \
        -r requirements.txt \
    && touch /home/vscode/.rtlscout_provisioned

# ---------------- finish as the user/workspace the runtime expects ----------------
USER root
WORKDIR /workspaces/rtl_scout
