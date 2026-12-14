#!/usr/bin/env bash
# =============================================================================
#  build_hep.sh  --  from-source HEP stack in ~/High-Energy
#
#  Layout:  source/   downloads + extracted tarballs
#           build/    out-of-tree build dirs (cmake projects)
#           install/<prog>/   one prefix per program
#           venv/     Python venv (created FROM the conda "hep" env's python)
#           logs/     one log per stage;   .stamps/  finished-stage markers
#
#  Usage:   ./build_hep.sh                 # run every stage (resumable)
#           ./build_hep.sh preflight       # only check that all URLs exist
#           ./build_hep.sh root pythia8    # run selected stages only
#           FORCE=1 ./build_hep.sh root    # redo a stage
#
#  Stages (in order):
#   apt venv fastjet fjcontrib hepmc2 root hepmc3 lhapdf pdfsets pythia8
#   yoda rivet delphes openloops madgraph7 mg5amc pth envfile verify
#
#  Design notes
#   * Compilers/cmake come from apt (system toolchain). The conda "hep" env is
#     used ONLY as the source of the Python interpreter (the venv is made from
#     it) and is kept out of PATH while building, so conda's own root/lhapdf/
#     fastjet cannot leak into the build.
#   * Everything is linked to each other through explicit --with-xxx= flags.
#   * ALL versions below are variables. Run `./build_hep.sh preflight` first;
#     it HEAD-checks every URL so a wrong/moved version is caught in seconds.
# =============================================================================
set -Eeuo pipefail

# ----------------------------- user settings ---------------------------------
HEP_ROOT="${HEP_ROOT:-$HOME/High-Energy}"
CONDA_ENV_NAME="${CONDA_ENV_NAME:-hep}"
CONDA_BASE="${CONDA_BASE:-$(conda info --base 2>/dev/null || echo "$HOME/miniforge3")}"

# ----------------------------- versions (edit!) ------------------------------
V_FASTJET=3.4.3
V_FJCONTRIB=1.101
V_HEPMC2=2.06.11
V_ROOT=6.40.04
V_HEPMC3=3.3.0
V_LHAPDF=6.5.5
V_PYTHIA=8315            # 8.315
V_YODA=2.0.3
V_RIVET=4.1.1
V_DELPHES=3.5.0
V_OPENLOOPS=2.1.2
V_MG5AMC=3.6.5           # optional NLO-capable MG5_aMC (stage mg5amc)

URL_FASTJET="http://fastjet.fr/repo/fastjet-${V_FASTJET}.tar.gz"
URL_FJCONTRIB="https://fastjet.hepforge.org/contrib/downloads/fjcontrib-${V_FJCONTRIB}.tar.gz"
URL_HEPMC2="https://hepmc.web.cern.ch/hepmc/releases/HepMC-${V_HEPMC2}.tgz"
URL_ROOT="https://root.cern/download/root_v${V_ROOT}.source.tar.gz"
URL_HEPMC3="https://hepmc.web.cern.ch/hepmc/releases/HepMC3-${V_HEPMC3}.tar.gz"
URL_LHAPDF="https://www.hepforge.org/archive/lhapdf/LHAPDF-${V_LHAPDF}.tar.gz"
URL_PYTHIA="https://pythia.org/download/pythia83/pythia${V_PYTHIA}.tgz"
URL_YODA="https://www.hepforge.org/archive/yoda/YODA-${V_YODA}.tar.bz2"
URL_RIVET="https://www.hepforge.org/archive/rivet/Rivet-${V_RIVET}.tar.bz2"
URL_DELPHES="https://cp3.irmp.ucl.ac.be/downloads/Delphes-${V_DELPHES}.tar.gz"
URL_MG5AMC="https://launchpad.net/mg5amcnlo/3.0/3.6.x/+download/MG5_aMC_v${V_MG5AMC}.tar.gz"
GIT_MG7="https://github.com/MadGraphTeam/MadGraph7.git"
GIT_OPENLOOPS="https://gitlab.com/openloops/OpenLoops.git"

LHAPDF_SETS=(NNPDF40_nlo_as_01180 NNPDF40_lo_as_01180 NNPDF31_nlo_as_0118_luxqed
             CT18NLO MSHT20nlo_as118 PDF4LHC21_40)

# ----------------------------- paths -----------------------------------------
SRC="$HEP_ROOT/source"; BUILD="$HEP_ROOT/build"; PREFIX="$HEP_ROOT/install"
VENV="$HEP_ROOT/venv";  LOGS="$HEP_ROOT/logs";   STAMPS="$HEP_ROOT/.stamps"
CONDA_PY="$CONDA_BASE/envs/$CONDA_ENV_NAME/bin/python"
mkdir -p "$SRC" "$BUILD" "$PREFIX" "$LOGS" "$STAMPS" "$HEP_ROOT/analyses"

# Clean environment: nothing from conda / old shells may leak into the builds
for v in $(env | grep -E '^(CONDA|CC|CXX|FC|F77|CFLAGS|CXXFLAGS|CPPFLAGS|LDFLAGS|PKG_CONFIG_PATH|LD_LIBRARY_PATH|PYTHONPATH|ROOTSYS|LHAPDF|PYTHIA)' | cut -d= -f1); do unset "$v"; done
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export CXXFLAGS="-O2" CFLAGS="-O2" FFLAGS="-O2"

MEM_GB=$(awk '/MemTotal/{print int($2/1048576)}' /proc/meminfo)
JOBS=$(( MEM_GB/2 < 1 ? 1 : MEM_GB/2 )); NPROC=$(nproc); (( JOBS > NPROC )) && JOBS=$NPROC
JOBS="${JOBS_OVERRIDE:-$JOBS}"

log()  { printf '\n\033[1;36m[hep] %s\033[0m\n' "$*"; }
warn() { printf '\n\033[1;33m[hep][WARN] %s\033[0m\n' "$*"; }

fetch()  { [[ -s "$SRC/$2" ]] || wget --progress=dot:giga -c -O "$SRC/$2" "$1"; }  # url file
unpack() { # file -> prints top-level dir name, extracts if needed
  local top; top=$(tar -tf "$SRC/$1" 2>/dev/null | head -1 | cut -d/ -f1)
  [[ -d "$SRC/$top" ]] || tar -xf "$SRC/$1" -C "$SRC"
  echo "$top"
}

export_paths() {  # make already-built programs visible to later stages
  local d l
  for d in "$PREFIX"/*; do
    [[ -d $d ]] || continue
    [[ -d $d/bin ]] && PATH="$d/bin:$PATH"
    for l in lib lib64; do [[ -d $d/$l ]] && LD_LIBRARY_PATH="$d/$l:${LD_LIBRARY_PATH:-}"; done
    CMAKE_PREFIX_PATH="$d:${CMAKE_PREFIX_PATH:-}"
    for l in lib lib64; do [[ -d $d/$l/pkgconfig ]] && PKG_CONFIG_PATH="$d/$l/pkgconfig:${PKG_CONFIG_PATH:-}"; done
  done
  [[ -d $VENV/bin ]] && PATH="$VENV/bin:$PATH"
  # conda lib dir LAST: only so libpython3.x.so is found at runtime
  LD_LIBRARY_PATH="${LD_LIBRARY_PATH:-}:$CONDA_BASE/envs/$CONDA_ENV_NAME/lib"
  [[ -d $PREFIX/root ]] && export ROOTSYS="$PREFIX/root"
  export PATH LD_LIBRARY_PATH CMAKE_PREFIX_PATH PKG_CONFIG_PATH
  PY="$VENV/bin/python"
  PYVER=$("$PY" -c 'import sys;print("%d.%d"%sys.version_info[:2])' 2>/dev/null || echo 3.12)
  PYINC=$("$PY" -c 'import sysconfig;print(sysconfig.get_paths()["include"])' 2>/dev/null || true)
}

# ----------------------------- preflight -------------------------------------
stage_preflight() {
  local bad=0 n u
  for n in FASTJET FJCONTRIB HEPMC2 ROOT HEPMC3 LHAPDF PYTHIA YODA RIVET DELPHES MG5AMC; do
    u="URL_$n"; u="${!u}"
    code=$(curl -sIL -o /dev/null -m 25 -w '%{http_code}' "$u" || echo 000)
    printf '%-10s %s  %s\n' "$n" "$code" "$u"; [[ $code == 200 ]] || bad=1
  done
  for g in "$GIT_MG7" "$GIT_OPENLOOPS"; do
    git ls-remote -q "$g" HEAD >/dev/null 2>&1 && echo "git OK   $g" || { echo "git FAIL $g"; bad=1; }
  done
  [[ -x $CONDA_PY ]] && echo "conda python: $($CONDA_PY --version) ($CONDA_PY)" || { echo "MISSING $CONDA_PY"; bad=1; }
  (( bad )) && warn "Some URLs failed (hepforge is sometimes flaky). Fix versions/URLs at the top of this script." || log "Preflight OK"
}

# ----------------------------- stages ----------------------------------------
stage_apt() {
  sudo apt-get update
  sudo apt-get install -y \
    build-essential gfortran cmake ninja-build git git-lfs wget curl rsync unzip bzip2 xz-utils \
    autoconf automake libtool pkg-config swig gawk bc patch file ca-certificates \
    zlib1g-dev libbz2-dev liblzma-dev libzstd-dev liblz4-dev libxxhash-dev libpcre2-dev \
    libssl-dev libcurl4-openssl-dev libxml2-dev libsqlite3-dev libreadline-dev libffi-dev \
    libx11-dev libxext-dev libxft-dev libxpm-dev libgl1-mesa-dev libglu1-mesa-dev libglew-dev \
    libfftw3-dev libgsl-dev libgraphviz-dev libtbb-dev libpng-dev libjpeg-dev libgif-dev libtiff-dev \
    libboost-dev libhdf5-dev python3-dev python3-venv \
    texlive-latex-extra texlive-fonts-recommended texlive-science dvipng ghostscript imagemagick \
    gnuplot-nox tcsh
}

stage_venv() {
  [[ -x $CONDA_PY ]] || { echo "conda env '$CONDA_ENV_NAME' python not found at $CONDA_PY"; exit 1; }
  [[ -d $VENV ]] || "$CONDA_PY" -m venv "$VENV"
  export_paths
  pip install -U pip setuptools wheel
  pip install numpy scipy pandas matplotlib seaborn sympy cython pybind11 \
      ipython jupyterlab ipykernel h5py tqdm numba numexpr pyyaml uncertainties lmfit iminuit emcee \
      scikit-learn networkx statsmodels \
      uproot awkward vector hist boost-histogram mplhep particle pylhe pyhf \
      qutip cvxpy
  # qutip/cvxpy = quantum-information toolkit: density matrices, partial transpose
  # (Peres-Horodecki), concurrence, SDP entanglement witnesses.
}

stage_fastjet() {
  export_paths; fetch "$URL_FASTJET" "fastjet-$V_FASTJET.tar.gz"
  local d; d=$(unpack "fastjet-$V_FASTJET.tar.gz"); cd "$SRC/$d"
  ./configure --prefix="$PREFIX/fastjet" --enable-allcxxplugins --enable-pyext PYTHON="$PY"
  make -j"$JOBS"; make install
}

stage_fjcontrib() {
  export_paths; fetch "$URL_FJCONTRIB" "fjcontrib-$V_FJCONTRIB.tar.gz"
  local d; d=$(unpack "fjcontrib-$V_FJCONTRIB.tar.gz"); cd "$SRC/$d"
  ./configure --fastjet-config="$PREFIX/fastjet/bin/fastjet-config" --prefix="$PREFIX/fjcontrib" \
              CXXFLAGS="-O2 -fPIC"
  make -j"$JOBS"; make install
  make fragile-shared -j"$JOBS"; make fragile-shared-install   # one libfastjetcontribfragile.so
}

stage_hepmc2() {
  export_paths; fetch "$URL_HEPMC2" "HepMC-$V_HEPMC2.tgz"
  local d; d=$(unpack "HepMC-$V_HEPMC2.tgz"); mkdir -p "$BUILD/hepmc2"; cd "$BUILD/hepmc2"
  cmake -G Ninja "$SRC/$d" -DCMAKE_INSTALL_PREFIX="$PREFIX/hepmc2" -Dmomentum=GEV -Dlength=MM \
        -Dbuild_docs=OFF -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DCMAKE_BUILD_TYPE=Release
  ninja -j"$JOBS"; ninja install
}

stage_root() {   # heavy: 1-2 h, ~3 GB RAM per job
  export_paths; fetch "$URL_ROOT" "root_v$V_ROOT.source.tar.gz"
  local d; d=$(unpack "root_v$V_ROOT.source.tar.gz"); mkdir -p "$BUILD/root"; cd "$BUILD/root"
  cmake -G Ninja "$SRC/$d" -DCMAKE_INSTALL_PREFIX="$PREFIX/root" -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_CXX_STANDARD=20 -DPython3_EXECUTABLE="$PY" \
        -Dpyroot=ON -Dminuit2=ON -Droofit=ON -Dtmva=ON -Dopengl=ON -Dfftw3=ON -Dgsl_shared=ON \
        -Dwebgui=OFF -Dxrootd=OFF -Dmysql=OFF -Dfail-on-missing=OFF
  cmake --build . -- -j"$JOBS"; cmake --install .
}

stage_hepmc3() { # needs ROOT (ROOT I/O) ; python bindings in the venv's interpreter
  export_paths; fetch "$URL_HEPMC3" "HepMC3-$V_HEPMC3.tar.gz"
  local d; d=$(unpack "HepMC3-$V_HEPMC3.tar.gz"); mkdir -p "$BUILD/hepmc3"; cd "$BUILD/hepmc3"
  cmake -G Ninja "$SRC/$d" -DCMAKE_INSTALL_PREFIX="$PREFIX/hepmc3" -DCMAKE_BUILD_TYPE=Release \
        -DHEPMC3_CXX_STANDARD=17 -DHEPMC3_ENABLE_ROOTIO=ON -DROOT_DIR="$PREFIX/root/cmake" \
        -DHEPMC3_ENABLE_PYTHON=ON -DHEPMC3_PYTHON_VERSIONS="$PYVER" -DPython_EXECUTABLE="$PY" \
        -DHEPMC3_BUILD_EXAMPLES=OFF -DHEPMC3_ENABLE_TEST=OFF -DHEPMC3_BUILD_DOCS=OFF
  ninja -j"$JOBS"; ninja install
}

stage_lhapdf() {
  export_paths; fetch "$URL_LHAPDF" "LHAPDF-$V_LHAPDF.tar.gz"
  local d; d=$(unpack "LHAPDF-$V_LHAPDF.tar.gz"); cd "$SRC/$d"
  PYTHON="$PY" ./configure --prefix="$PREFIX/lhapdf"
  make -j"$JOBS"; make install
}

stage_pdfsets() {
  export_paths; export LHAPDF_DATA_PATH="$PREFIX/lhapdf/share/LHAPDF"
  mkdir -p "$LHAPDF_DATA_PATH"
  for s in "${LHAPDF_SETS[@]}"; do lhapdf install "$s" || warn "PDF set $s failed (retry: lhapdf install $s)"; done
  # NNPDF31_*_luxqed = photon PDF -> needed for QED / EW corrections
}

stage_pythia8() {
  export_paths; fetch "$URL_PYTHIA" "pythia$V_PYTHIA.tgz"
  local d; d=$(unpack "pythia$V_PYTHIA.tgz"); cd "$SRC/$d"
  ./configure --prefix="$PREFIX/pythia8" \
      --with-hepmc3="$PREFIX/hepmc3" --with-hepmc2="$PREFIX/hepmc2" \
      --with-lhapdf6="$PREFIX/lhapdf" --with-fastjet3="$PREFIX/fastjet" \
      --with-root="$PREFIX/root" --with-gzip \
      --with-python-include="$PYINC" --with-python-bin="$VENV/bin/" \
      --cxx-common="-O2 -fPIC -std=c++17"
  make -j"$JOBS"; make install
}

stage_yoda() {
  export_paths; fetch "$URL_YODA" "YODA-$V_YODA.tar.bz2"
  local d; d=$(unpack "YODA-$V_YODA.tar.bz2"); cd "$SRC/$d"
  PYTHON="$PY" ./configure --prefix="$PREFIX/yoda" --enable-root
  make -j"$JOBS"; make install
}

stage_rivet() {
  export_paths; fetch "$URL_RIVET" "Rivet-$V_RIVET.tar.bz2"
  local d; d=$(unpack "Rivet-$V_RIVET.tar.bz2"); cd "$SRC/$d"
  PYTHON="$PY" ./configure --prefix="$PREFIX/rivet" --with-yoda="$PREFIX/yoda" \
      --with-hepmc3="$PREFIX/hepmc3" --with-fastjet="$PREFIX/fastjet" \
      --with-fjcontrib="$PREFIX/fjcontrib"
  make -j"$JOBS"; make install
}

stage_delphes() {  # built IN-TREE inside install/ because MadGraph wants the source layout
  export_paths; fetch "$URL_DELPHES" "Delphes-$V_DELPHES.tar.gz"
  [[ -d $PREFIX/delphes ]] || { tar -xf "$SRC/Delphes-$V_DELPHES.tar.gz" -C "$PREFIX"; mv "$PREFIX/Delphes-$V_DELPHES" "$PREFIX/delphes"; }
  cd "$PREFIX/delphes"
  export PYTHIA8="$PREFIX/pythia8"
  make -j"$JOBS" HAS_PYTHIA8=true
}

stage_openloops() { # one-loop amplitudes for NLO QCD/EW (bundles Collier); in-tree
  export_paths
  [[ -d $PREFIX/openloops ]] || git clone --depth 1 -b "OpenLoops-$V_OPENLOOPS" "$GIT_OPENLOOPS" "$PREFIX/openloops"
  cd "$PREFIX/openloops"
  ./scons -j"$JOBS"
  ./openloops libinstall ppll pptt || warn "OpenLoops process download failed; retry: ./openloops libinstall pptt"
}

stage_madgraph7() {
  export_paths
  [[ -d $PREFIX/madgraph7 ]] || git clone --depth 1 "$GIT_MG7" "$PREFIX/madgraph7"
  cd "$PREFIX/madgraph7"
  "$PY" madspace/install.py
  cat > "$BUILD/mg7_setup.cmd" <<EOF
set fastjet $PREFIX/fastjet/bin/fastjet-config
set lhapdf_py3 $PREFIX/lhapdf/bin/lhapdf-config
set pythia8_path $PREFIX/pythia8
set hepmc_path $PREFIX/hepmc3
set delphes_path $PREFIX/delphes
install MadAnalysis5
save options
exit
EOF
  ./bin/madgraph "$BUILD/mg7_setup.cmd" || warn "MG7 option names may differ in your alpha; set them by hand inside ./bin/madgraph (see 'help set')"
  # MadSpin: bundled with MadGraph; enable via the 'madspin' switch in the launch menu.
  # If MG7 prefers its own Pythia8 interface:   install pythia8   (inside MG7)
}

stage_mg5amc() {   # OPTIONAL stable NLO-capable MG5_aMC (MadLoop, OpenLoops, MadSpin, QED-NLO)
  export_paths; fetch "$URL_MG5AMC" "MG5_aMC_v$V_MG5AMC.tar.gz"
  [[ -d $PREFIX/mg5amc ]] || { tar -xf "$SRC/MG5_aMC_v$V_MG5AMC.tar.gz" -C "$PREFIX"; mv "$PREFIX"/MG5_aMC_v* "$PREFIX/mg5amc"; }
  cd "$PREFIX/mg5amc"
  cat > "$BUILD/mg5_setup.cmd" <<EOF
set fastjet $PREFIX/fastjet/bin/fastjet-config
set lhapdf_py3 $PREFIX/lhapdf/bin/lhapdf-config
set pythia8_path $PREFIX/pythia8
set hepmc_path $PREFIX/hepmc3
set delphes_path $PREFIX/delphes
install collier
install ninja
install MadAnalysis5
save options
exit
EOF
  "$PY" bin/mg5_aMC "$BUILD/mg5_setup.cmd" || warn "mg5amc option step had errors; check logs"
}

stage_pth() {  # make the venv see every installed python module without env vars
  export_paths
  local sp; sp=$("$PY" -c 'import sysconfig;print(sysconfig.get_paths()["purelib"])')
  { find "$PREFIX" -type d -name site-packages -not -path '*/delphes/*'
    echo "$PREFIX/root/lib/root"; echo "$PREFIX/pythia8/lib"
    find "$PREFIX/hepmc3" -maxdepth 5 -type d -name 'pyHepMC3*' -printf '%h\n' 2>/dev/null
  } | sort -u | while read -r p; do [[ -d $p ]] && echo "$p"; done > "$sp/hep_stack.pth"
  log "wrote $sp/hep_stack.pth"; cat "$sp/hep_stack.pth"
}

stage_envfile() {
  cat > "$HEP_ROOT/hep_env.sh" <<'EOF'
# Sourced by the `hep` alias.  Activates conda env -> venv -> HEP stack.
export HEP_ROOT="@HEP_ROOT@"
export HEP_PREFIX="$HEP_ROOT/install"
if type conda >/dev/null 2>&1; then conda activate @CONDA_ENV@; fi
source "$HEP_ROOT/venv/bin/activate"
P="$HEP_PREFIX"

[ -f "$P/root/bin/thisroot.sh" ] && source "$P/root/bin/thisroot.sh"
export FASTJET="$P/fastjet" FJCONTRIB="$P/fjcontrib" HEPMC2_DIR="$P/hepmc2" HEPMC3_DIR="$P/hepmc3"
export LHAPDF="$P/lhapdf" LHAPDF_DATA_PATH="$P/lhapdf/share/LHAPDF"
export PYTHIA8="$P/pythia8" PYTHIA8DATA="$P/pythia8/share/Pythia8/xmldoc"
export YODA="$P/yoda" RIVET="$P/rivet" RIVET_ANALYSIS_PATH="$HEP_ROOT/analyses"
export DELPHES="$P/delphes" OPENLOOPS_PATH="$P/openloops" MG7="$P/madgraph7" MG5AMC="$P/mg5amc"

for d in fastjet fjcontrib hepmc2 hepmc3 lhapdf pythia8 yoda rivet delphes openloops madgraph7 mg5amc; do
  [ -d "$P/$d/bin" ]   && PATH="$P/$d/bin:$PATH"
  [ -d "$P/$d/lib" ]   && LD_LIBRARY_PATH="$P/$d/lib:$LD_LIBRARY_PATH"
  [ -d "$P/$d/lib64" ] && LD_LIBRARY_PATH="$P/$d/lib64:$LD_LIBRARY_PATH"
  [ -d "$P/$d/lib/pkgconfig" ] && PKG_CONFIG_PATH="$P/$d/lib/pkgconfig:$PKG_CONFIG_PATH"
  CMAKE_PREFIX_PATH="$P/$d:$CMAKE_PREFIX_PATH"
done
PATH="$DELPHES:$MG7/bin:$MG5AMC/bin:$PATH"
LD_LIBRARY_PATH="$LD_LIBRARY_PATH:$CONDA_PREFIX/lib"   # libpython at the end
export PATH LD_LIBRARY_PATH PKG_CONFIG_PATH CMAKE_PREFIX_PATH
# tab-completion for rivet
[ -f "$P/rivet/etc/bash_completion.d/rivet-completion" ] && source "$P/rivet/etc/bash_completion.d/rivet-completion"
hep_off() { deactivate 2>/dev/null; conda deactivate 2>/dev/null; }
echo "HEP stack loaded (conda:@CONDA_ENV@ + venv). 'hep_off' to leave."
EOF
  sed -i "s|@HEP_ROOT@|$HEP_ROOT|g; s|@CONDA_ENV@|$CONDA_ENV_NAME|g" "$HEP_ROOT/hep_env.sh"
  grep -q "alias hep=" "$HOME/.bashrc" 2>/dev/null || \
    printf "\n# HEP stack\nalias hep='source %s/hep_env.sh'\n" "$HEP_ROOT" >> "$HOME/.bashrc"
  log "alias added to ~/.bashrc  ->  open a new terminal and type: hep"
}

stage_verify() {
  export_paths
  echo "--- versions ---"
  root-config --version; fastjet-config --version; lhapdf-config --version
  pythia8-config --version; yoda-config --version; rivet-config --version
  HepMC3-config --version; "$PREFIX/hepmc2/bin/../lib/libHepMC.so" 2>/dev/null; ls "$PREFIX/hepmc2/lib" | head -3
  "$PY" - <<'EOF'
import importlib
for m in ["numpy","scipy","pandas","matplotlib","qutip","cvxpy","uproot","ROOT","pythia8","lhapdf","yoda","rivet","pyHepMC3"]:
    try:
        mod = importlib.import_module(m); print(f"{m:12s} OK  {getattr(mod,'__version__','')}")
    except Exception as e:
        print(f"{m:12s} FAIL {type(e).__name__}: {str(e)[:70]}")
EOF
}

# ----------------------------- driver ----------------------------------------
ALL=(apt venv fastjet fjcontrib hepmc2 root hepmc3 lhapdf pdfsets pythia8 yoda rivet delphes openloops madgraph7 mg5amc pth envfile verify)

run_stage() {
  local n=$1
  if [[ -f $STAMPS/$n && -z ${FORCE:-} ]]; then log "skip $n (done; FORCE=1 to redo)"; return; fi
  log "=== stage: $n  (jobs=$JOBS) ==="
  "stage_$n" 2>&1 | tee "$LOGS/$n.log"
  touch "$STAMPS/$n"
}

if (( $# == 0 )); then
  stage_preflight
  for s in "${ALL[@]}"; do run_stage "$s"; done
else
  for s in "$@"; do
    if [[ $s == preflight ]]; then stage_preflight; else run_stage "$s"; fi
  done
fi
log "Done. Open a new terminal and type:  hep"
