class Knoodle < Formula
  desc "Command-line knot-theory tools: PolyFold and the knoodle utilities"
  homepage "https://github.com/HenrikSchumacher/Knoodle"

  # Self-contained vendored source tarball, built by scripts/make-source-tarball.sh
  # and attached to the GitHub release: submodules baked in, the pcg-cpp dep
  # vendored, the KLUT data included, and NO Git-LFS. This replaces the old
  # git+LFS+submodule clone -- so no git-lfs dependency, no SSH-submodule URL
  # rewriting, and no Git-LFS bandwidth billed to the source repo.
  url "https://github.com/HenrikSchumacher/Knoodle/releases/download/v1.2.1/knoodle-1.2.1-vendored.tar.gz"
  sha256 "f379eb723ccfb21b8ab50b4ed99aa020afd15bdeeb21a767f7f254f49abfb389"
  license "MIT"

  pour_bottle? do
    reason "This formula requires CPU-specific optimizations for maximum performance"
    satisfy { false }
  end

  # Build with the makefiles' own flags (-O3 -march=native -mtune=native). Under
  # Homebrew's default "superenv", a bare `clang++` is Homebrew's compiler shim,
  # which strips -O3, -march=native and -mtune=native and adds -Os, so every macOS
  # build from January 2026 through 1.2.1 was -Os. `env :std` turns superenv off,
  # so the compile line the makefiles write is the one that runs. It must sit
  # here at class level: inside `def install` it did nothing. Homebrew keeps
  # `env :std` for third-party taps (Homebrew/brew e2d1139, 2026-11-20). If it is
  # ever withdrawn, the superenv fallback is `ENV.O3` plus
  # `ENV.runtime_cpu_detection` in `install`, which keeps -O3 -march=native but
  # still drops -mtune=native. Linux was never affected: it calls Homebrew's gcc
  # by absolute path, which bypasses the shim.
  env :std

  # boost: headers for the tools, plus boost_program_options for PolyFold.
  # suite-sparse: UMFPACK, linked by the tools and PolyFold. Nothing links METIS,
  # and Clp is compiled only under -DKNOODLE_USE_CLP, which Knoodle's makefiles
  # never set (v1.0.6 did not either), so both were dropped at 1.1.0.
  depends_on "boost"
  depends_on "suite-sparse"

  # Build with Homebrew's recent gcc on Linux instead of the system g++. The
  # system gcc on the runner (13/14) trips a function_traits<bool*> instantiation
  # in PolyFold that newer gcc (15/16, which builds fine on Henrik's machine)
  # may not. See HenrikSchumacher/Knoodle#15.
  on_linux do
    depends_on "gcc"
  end

  def install
    if OS.linux?
      ohai "Linux detected: building with Homebrew gcc for a recent C++ toolchain"
      ohai "This installation may take 5-10 minutes"
    end

    # The vendored tarball is already a complete source tree: submodules and the
    # pcg-cpp dep are baked in, the KLUT data is included, and there is no Git-LFS
    # or .gitmodules. So there is nothing to clone, init, or URL-rewrite here --
    # build directly from the extracted sources.

    ENV["KNOODLE_VERSION"] = version.to_s
    ENV["HOMEBREW_PREFIX"] = HOMEBREW_PREFIX

    # The makefiles hardcode CXX with a plain `=` (devel/PolyFold/makefile sets
    # `CXX = clang++` on macOS; as of Knoodle 1.0.3 it even pinned an absolute,
    # machine-specific llvm@18 path), so the compiler must be
    # overridden on the make command line, not via ENV: command-line make vars
    # beat a Makefile's own `=` assignment, but ENV vars don't. On Linux, point
    # it at Homebrew's gcc (g++-NN); on macOS, force the configured clang (under
    # `env :std`, ENV.cxx is the absolute path to Apple's clang++).
    make_args = []
    if OS.mac?
      ENV["CXX"] = ENV.cxx
      ENV["CC"] = ENV.cc
      make_args << "CXX=#{ENV.cxx}"
      make_args << "CC=#{ENV.cc}"
    else
      gcc = Formula["gcc"]
      ver = gcc.version.major
      # System gcc 13/14 on the runner hits a function_traits<bool*> error in
      # PolyFold that Homebrew gcc 16 doesn't. (The separate gcc-16 -Wchanges-meaning
      # issue is already fixed upstream, so no suppression flag is needed.)
      make_args << "CXX=#{gcc.opt_bin}/g++-#{ver}"
      make_args << "CC=#{gcc.opt_bin}/gcc-#{ver}"
      ohai "Building with Homebrew gcc: #{make_args.join(" ")}"
    end

    # Low-memory guard. Each binary is a single huge -O3 -march=native C++20
    # translation unit over heavily-templated headers (Tensors, MCFClass, Boost),
    # so one g++ process can need several GB of RAM. WSL2 defaults to ~50% of host
    # RAM, so a modest laptop can OOM-kill cc1plus mid-compile -- a failure CI's
    # 16 GB runners never see. Warn up front when available memory looks tight.
    if OS.linux? && (avail_gb = available_memory_gb) && avail_gb < 4.0
      opoo format("Only %.1f GB of RAM is available.", avail_gb)
      opoo "This build compiles each tool as one large g++ process and may be"
      opoo "OOM-killed. If it fails, see the memory guidance printed below."
    end

    # Build and install PolyFold, then the knoodle command-line tools
    # (knoodlesimplify, knoodledraw, knoodleidentify, knoodleprove). On Linux a
    # killed compiler is almost always an out-of-memory kill, so add memory
    # guidance to any build failure before letting Homebrew's error propagate.
    #
    # PolyFold lives in devel/PolyFold as of Knoodle 1.1.0 (upstream moved it in
    # its "Grand cleanup"). Upstream's test/release_tarball_check now builds the
    # tools and PolyFold from the release tarball exactly as below, so a move like
    # that fails upstream's tests instead of this formula.
    begin
      ohai "Building PolyFold (knot-tightening tool)..."
      cd "devel/PolyFold" do
        system "make", *make_args
        system "make", "install", "PREFIX=#{prefix}", *make_args
      end

      ohai "Building knoodle tools (simplify / draw / identify / prove)..."
      cd "tools" do
        system "make", *make_args
        system "make", "install", "PREFIX=#{prefix}", *make_args
      end
    rescue
      # A killed compiler on Linux is almost always an out-of-memory kill. The
      # guidance is tailored for WSL2, where the fix is a host-side limit.
      if OS.linux?
        oom_guidance = <<~EOS
          The build may have run out of memory: each tool is one large, heavily
          templated g++ compile that can need several GB of RAM. A failure reading
          "internal compiler error: Killed (program cc1plus)" is an out-of-memory kill.
        EOS
        oom_guidance += if wsl?
          <<~EOS

            You appear to be on WSL2, which defaults to ~50% of host RAM. Raise the
            limit by creating C:\\Users\\<you>\\.wslconfig with:

              [wsl2]
              memory=8GB
              swap=8GB

            then run "wsl --shutdown" in Windows PowerShell and reopen your distro
            before retrying `brew install knoodle`.
          EOS
        else
          "\nFree up memory (close other apps) or add swap space, then retry.\n"
        end
        opoo oom_guidance
      end
      raise
    end

    # NOTE: deliberately NO header installation. Knoodle's headers are not
    # self-contained -- compiling against them needs the full transitive tree of
    # vendored deps (Tensors, submodules, pcg-cpp, ...), which is out of scope for
    # a Homebrew formula. This formula ships only the command-line tools; users who
    # want to build their own Knoodle projects should clone the upstream repo (or
    # add it as a submodule). See the caveats below.
    ohai "Installing documentation..."
    doc.install "README.md" if File.exist?("README.md")

    # Install the KLUT (knot lookup table: Klut_Keys_NN.bin + Klut_Values_NN.tsv
    # pairs, ~23 MB, baked into the vendored tarball) into the standard Homebrew
    # package-data location -- pkgshare, i.e. share/knoodle -> /opt/homebrew/share/knoodle/Klut.
    #
    # As of knoodle 1.0.4+, knoodleidentify resolves its own executable via the OS
    # (macOS _NSGetExecutablePath, Linux /proc/self/exe) rather than trusting argv[0],
    # and its search order includes <exe>/../share/knoodle/Klut. For a keg whose bin/
    # is symlinked into the prefix, that dereferences to exactly this pkgshare dir, so
    # the tool finds the KLUT with no env var and no CWD/argv0 dependence. (Earlier
    # 1.0.x needed an env-script wrapper pinning $KNOODLE_KLUT_DIR because argv[0] was
    # resolved against the CWD; the 1.0.4 real-exe-path fix -- our upstream handoff --
    # makes the wrapper unnecessary, so it's gone.)
    ohai "Installing the KLUT (knot lookup table) for knoodleidentify..."
    pkgshare.install "data/Klut"

    ohai "Installation complete!"
    puts "Test with: #{bin}/polyfold --help"
    puts "           #{bin}/knoodlesimplify --help"
    puts "           #{bin}/knoodledraw --help"
    puts "           #{bin}/knoodleidentify --help"
    puts "           #{bin}/knoodleprove --help"
  end

  def caveats
    os_name = OS.mac? ? "macOS" : "Linux"
    compiler_info = if OS.linux?
      "Homebrew gcc"
    else
      "the system clang"
    end
    linux_note =
      if wsl?
        # WSL2-specific guidance: the environment quirks that differ from a plain
        # Ubuntu box (WSL version, distro, prefix/filesystem, SSH keys) and the
        # ~50%-RAM OOM trap.
        <<~EOS

          Running under WSL:
            * Use WSL 2, not WSL 1 -- WSL 1 has known issues with Homebrew binaries.
            * Ubuntu 24.04 is recommended (Tier 1 Homebrew support); 22.04 also works.
            * Keep Homebrew at its default prefix (/home/linuxbrew/.linuxbrew) and build
              from your Linux home, not a Windows path under /mnt/c.
            * No GitHub SSH key or Git-LFS needed -- the source is a self-contained tarball.
            * Building is memory-heavy. WSL2 defaults to ~50% of host RAM; if a build is
              OOM-killed ("Killed (program cc1plus)"), set a higher limit in
              C:\\Users\\<you>\\.wslconfig under [wsl2] (e.g. "memory=8GB"), run
              "wsl --shutdown" in Windows, then reinstall.
        EOS
      elsif OS.linux?
        # A heads-up for rebuilds (e.g. `brew install --HEAD`), where a low-RAM
        # machine may OOM-kill the compiler.
        "\nBuilding from source is memory-heavy; a low-RAM machine may need extra swap.\n"
      else
        ""
      end

    <<~EOS
      Knoodle has been installed with all tools optimized for #{os_name} using #{compiler_info}:

      PolyFold (knot-tightening):
        #{bin}/polyfold

      knoodle tools (knot theory utilities):
        #{bin}/knoodlesimplify   simplify knot/link diagrams to PD codes
        #{bin}/knoodledraw       render diagrams as ASCII/Unicode art
        #{bin}/knoodleidentify   identify knot types via the KLUT
        #{bin}/knoodleprove      check the claims in a move-trace stream

      Note: On Linux this formula builds with Homebrew's gcc (a recent C++ toolchain
      is required). On macOS it builds with Apple Clang, and it is tested on macOS 15
      (Xcode 16.4) and macOS 26.

      This formula installs the command-line tools only, not the C++ headers: the
      Knoodle headers are not self-contained and need the full source tree to compile
      against. To build your own Knoodle-based project, clone the upstream repository
      (or add it as a submodule):
        #{homepage}
      #{linux_note}
    EOS
  end

  # WSL2 defaults to ~50% of host RAM, which can be too little for this
  # template-heavy build. True when running under WSL (WSL2 or WSL1).
  def wsl?
    OS.linux? && (ENV["WSL_DISTRO_NAME"].to_s != "" ||
      (File.readable?("/proc/version") &&
       File.read("/proc/version").match?(/microsoft|WSL/i)))
  end

  # MemAvailable from /proc/meminfo, in GiB, or nil if it can't be read.
  def available_memory_gb
    return unless File.readable?("/proc/meminfo")

    kb = File.read("/proc/meminfo")[/^MemAvailable:\s+(\d+)/, 1].to_i
    return unless kb.positive?

    kb / 1024.0 / 1024.0
  end

  test do
    # A real sampler run tests more than `--help` would (which exits 0 since
    # Knoodle 1.0.1): generate a couple of 8-edge samples with the
    # squared-gyradius statistic and confirm it writes its report. Upstream's
    # test/polyfold_check runs this exact invocation.
    system "#{bin}/polyfold", "-n", "8", "-N", "2", "-b", "2", "-s", "1", "-g", "-o", testpath
    assert_path_exists testpath/"Info.m"

    system "#{bin}/knoodlesimplify", "--help"
    system "#{bin}/knoodledraw", "--help"
    system "#{bin}/knoodleprove", "--help"
    # The tools self-describe from KNOODLE_VERSION (set in install above); check
    # the version actually reached the binary, not "unknown".
    assert_match version.to_s, shell_output("#{bin}/knoodleprove --version")

    # `--help` does NOT touch the KLUT, so it can't catch a missing-data install.
    # Confirm the lookup table landed in pkgshare, then have knoodleidentify name
    # a trefoil and 13a1 and check the names. An empty input is not enough: up to
    # 1.1.0, knoodleidentify read a subtable only when a knot of that size
    # arrived, so an empty run passed even with every keys file missing
    # (Knoodle's docs/klut-table-failure-audit.md). A 3- and a 13-crossing knot
    # read the smallest and the largest subtable on any version.
    #
    # Run from a scratch CWD that has no data/Klut, with no $KNOODLE_KLUT_DIR set.
    # The KLUT now lives only in pkgshare (no keg-local data/Klut), so the sole
    # candidate that can satisfy the lookup is <exe>/../share/knoodle/Klut resolved
    # from the real executable path -- i.e. this test exercises the 1.0.4+ exe-relative
    # resolution directly, and would go red if that regressed (which is exactly the
    # from-PATH failure the old argv[0] heuristic hid). A broken install exits
    # nonzero with an error naming the directory, and shell_output fails the test.
    #
    # Since 1.2.0, --verify-tables checks every installed table file's size and
    # SHA-256 against Klut_Manifest.txt (installed beside the tables by
    # `pkgshare.install "data/Klut"`) and exits nonzero on any mismatch.
    assert_path_exists pkgshare/"Klut/Klut_Values_03.tsv"
    assert_path_exists pkgshare/"Klut/Klut_Manifest.txt"
    system bin/"knoodleidentify", "--verify-tables"
    (testpath/"knots.tsv").write <<~EOS
      2 0 3 5 1
      0 4 1 3 1
      4 2 5 1 1
      k
      22 0 23 25 1
      0 6 1 5 1
      12 1 13 2 -1
      2 11 3 12 -1
      20 3 21 4 -1
      4 19 5 20 -1
      6 14 7 13 1
      10 8 11 7 1
      8 15 9 16 -1
      14 9 15 10 -1
      16 22 17 21 1
      24 17 25 18 -1
      18 23 19 24 -1
    EOS
    testpath.cd do
      assert_equal "K[3,1,1,\"e/r\"]\nK[13,1,1,\"e/r\"]\n",
                   shell_output("#{bin}/knoodleidentify --expanded knots.tsv")
    end
  end
end
