# frozen_string_literal: true

require "stringio"

RSpec.describe "Ctree::CLI create" do
  around do |ex|
    Dir.mktmpdir do |parent_dir|
      @parent = Pathname.new(parent_dir).realpath
      @work = @parent / "src"
      FileUtils.mkdir_p(@work.to_s)
      Dir.chdir(@work) { ex.run }
    end
  end

  before do
    system("git", "init", "-q", "-b", "master", out: File::NULL, err: File::NULL)
    system("git", "config", "user.email", "test@example.com")
    system("git", "config", "user.name", "Test")
    File.write(".env", "COMPOSE_PROJECT_NAME=src\nDB_PORT=5432\n")
    system("git", "add", ".env", out: File::NULL, err: File::NULL)
    system("git", "commit", "-q", "-m", "init", out: File::NULL, err: File::NULL)
  end

  # Stubs Clonefile to perform a real FileUtils.cp_r so the target directory
  # is properly populated for subsequent git/File operations.
  def stub_clonefile
    allow(Ctree::Clonefile).to receive(:available?).and_return(true)
    allow(Ctree::Clonefile).to receive(:clone) do |src, tgt|
      FileUtils.cp_r(src.to_s, tgt.to_s)
      true
    end
  end

  it "prints debug summary header regardless of log_prefix" do
    # ... reuse this file's existing successful `ctree create` setup/stubs ...
    FileUtils.mkdir_p((@work / ".ctree").to_s)
    File.write((@work / ".ctree" / "config.yml").to_s, "log_level: debug\nlog_prefix: false\n")
    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    expect { Ctree::CLI.run(["create", "wt1", "wt1"]) }
      .to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
      .and output(/=== create summary ===/).to_stdout
  end

  it "rejects an invalid worktree name" do
    expect {
      Ctree::CLI.run(["create", "Bad Name", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
  end

  it "refuses to create a worktree of a worktree" do
    existing_wt = @parent / "existing-wt"
    system("git", "-C", @work.to_s, "worktree", "add", "-b", "existing-branch",
           existing_wt.to_s, out: File::NULL, err: File::NULL)

    Dir.chdir(existing_wt.to_s) do
      expect {
        Ctree::CLI.run(["create", "wt2", "wt2"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        .and output(/must be run from a source repo, not from a worktree/).to_stderr
    end

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", existing_wt.to_s,
           out: File::NULL, err: File::NULL)
  end

  def docker_stubs
    [
      ["", "", true],   # docker info
      ["", "", true],   # docker ps source -- no running containers
      ["", "", true],   # docker images -- no source images to tag
      ["", "", true],   # docker volume ls -- no source volumes
      ["", "", true],   # docker volume ls -- pre-existing snapshot
      ["web\n", "", true], # docker compose config --services
      ["", "", true],   # docker compose up --no-start --no-build web
    ]
  end

  it "creates a sibling worktree on a new branch with updated .env" do
    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    expect {
      Ctree::CLI.run(["create", "wt1", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

    sibling = @work.parent / "wt1"
    expect(sibling).to be_directory
    env_content = (sibling / ".env").read
    expect(env_content).to include("COMPOSE_PROJECT_NAME=wt1")
    expect(env_content).to include("HOST_NAME=wt1")
    expect(env_content).to include("DB_PORT=5432")
    expect(env_content).not_to include("HOST_NAME_SUFFIX")

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "writes full output to the log file and keeps the console output minimal when --log-file is given" do
    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    Dir.mktmpdir do |log_dir|
      log_path = File.join(log_dir, "ctree.log")

      out = StringIO.new
      original_stdout = $stdout
      $stdout = out
      begin
        expect {
          Ctree::CLI.run(["create", "wt1", "wt1", "--log-file=#{log_path}"])
        }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
      ensure
        $stdout = original_stdout
      end

      console_output = out.string
      log_output = File.read(log_path)

      expect(log_output).to include("created worktree wt1")
      expect(log_output).to include("copied source content")
      expect(log_output).not_to match(/copied source content.*\d+s[,)]/)
      expect(log_output).not_to include("copying source content")
      expect(console_output).not_to include("copied source content")
      expect(console_output).to include("creating worktree wt1")
      expect(console_output).to match(/created worktree wt1 \(\d+s\)/)
      # Exactly the progress line and the completion line — no stray blank
      # line in between (e.g. from a raw `puts` bypassing LogFile.enabled?,
      # such as create.rb's promptable-.env-vars spacer).
      # The plain "copying source content" line is always printed on the console
      # (never to the log file), so it appears on stdout regardless of --log-file.
      expect(console_output).to eq("[ctree] creating worktree wt1\ncopying source content\n[ctree] created worktree wt1 (0s)\n")
    end

    sibling = @work.parent / "wt1"
    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "brings up each compose service individually rather than all at once" do
    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: [
      ["", "", true],                       # docker info
      ["", "", true],                       # docker ps source
      ["", "", true],                       # docker images
      ["", "", true],                       # docker volume ls -- no source volumes
      ["", "", true],                       # docker volume ls -- pre-existing snapshot
      ["web\nwebpack\njobs\n", "", true],   # docker compose config --services
      ["", "", true],                       # up --no-start --no-build web
      ["", "", true],                       # up --no-start --no-build webpack
      ["", "", true],                       # up --no-start --no-build jobs
    ])

    expect {
      Ctree::CLI.run(["create", "wt1", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

    sibling = @work.parent / "wt1"
    %w[web webpack jobs].each do |service|
      expect(Ctree::Sh).to have_received(:capture3).with(
        "docker", "compose", "--project-directory", sibling.to_s,
        "--project-name", "wt1", "up", "--no-start", "--no-build", service,
        chdir: sibling.to_s
      )
    end
    expect(Ctree::Sh).not_to have_received(:capture3).with(
      "docker", "compose", "--project-directory", sibling.to_s,
      "--project-name", "wt1", "up", "--no-start", "--no-build",
      chdir: sibling.to_s
    )

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  # Regression guard for CTR-002: docker compose resolves relative COMPOSE_FILE
  # entries against the OS-level cwd, not --project-directory. Every compose
  # call must therefore chdir into the target worktree, or shared volumes get
  # silently created as local copies from the source repo's override file.
  it "runs every docker compose call with chdir: pointing at the target worktree" do
    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    expect {
      Ctree::CLI.run(["create", "wt1", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

    sibling = @work.parent / "wt1"
    compose_calls = capture3_calls.select { |cmd, _| cmd.first(2) == ["docker", "compose"] }
    expect(compose_calls).not_to be_empty
    compose_calls.each do |cmd, opts|
      expect(cmd).to include("--project-directory", sibling.to_s)
      expect(opts[:chdir]).to eq(sibling.to_s)
    end

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "falls back to a single up --no-start --no-build when compose services can't be listed" do
    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: [
      ["", "", true],                 # docker info
      ["", "", true],                 # docker ps source
      ["", "", true],                 # docker images
      ["", "", true],                 # docker volume ls -- no source volumes
      ["", "", true],                 # docker volume ls -- pre-existing snapshot
      ["", "boom", false],            # docker compose config --services -- fails
      ["", "", true],                 # fallback: up --no-start --no-build (all services)
    ])

    expect {
      Ctree::CLI.run(["create", "wt1", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
      .and output(/could not list compose services/).to_stderr

    sibling = @work.parent / "wt1"
    expect(Ctree::Sh).to have_received(:capture3).with(
      "docker", "compose", "--project-directory", sibling.to_s,
      "--project-name", "wt1", "up", "--no-start", "--no-build",
      chdir: sibling.to_s
    )

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "writes HOST_NAME_SUFFIX to the worktree .env when configured" do
    FileUtils.mkdir_p((@work / ".ctree").to_s)
    File.write((@work / ".ctree" / "config.yml").to_s, "host_name_suffix: docker\n")

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    expect {
      Ctree::CLI.run(["create", "wt1", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

    sibling = @work.parent / "wt1"
    env_content = (sibling / ".env").read
    expect(env_content).to include("HOST_NAME_SUFFIX=docker")

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "reads and writes the configured env_filename instead of .env" do
    FileUtils.mkdir_p((@work / ".ctree").to_s)
    File.write((@work / ".ctree" / "config.yml").to_s, "env_filename: .env.custom\n")
    File.write((@work / ".env.custom").to_s, "COMPOSE_PROJECT_NAME=src\nDB_PORT=5432\n")
    system("git", "-C", @work.to_s, "add", ".ctree", ".env.custom", out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
           out: File::NULL, err: File::NULL)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    expect {
      Ctree::CLI.run(["create", "wt1", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
      .and output(/updated \.env\.custom/).to_stdout

    sibling = @work.parent / "wt1"
    env_content = (sibling / ".env.custom").read
    expect(env_content).to include("COMPOSE_PROJECT_NAME=wt1")
    expect(env_content).to include("HOST_NAME=wt1")

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "injects shared volumes into the compose override file and appends it to COMPOSE_FILE" do
    FileUtils.mkdir_p((@work / ".ctree").to_s)
    File.write((@work / ".ctree" / "config.yml").to_s,
               "share_volumes:\n  - yarn-cache\ncompose_override_file: docker-compose.local.ctree.yml\n")
    File.write((@work / ".env").to_s,
               "COMPOSE_PROJECT_NAME=src\nCOMPOSE_FILE=docker-compose.yml\nDB_PORT=5432\n")
    File.write((@work / "docker-compose.local.ctree.yml").to_s,
               "services:\n  web:\n    labels: []\n")
    system("git", "-C", @work.to_s, "add", ".", out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
           out: File::NULL, err: File::NULL)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile

    stub_sh(docker_capture3: [
      ["", "", true],                          # docker info
      ["", "", true],                          # docker ps source
      ["", "", true],                          # docker images
      ["src_yarn-cache\n", "", true],          # docker volume ls -- source has yarn-cache
      ["", "", true],                          # docker volume ls -- pre-existing snapshot
      ["web\n", "", true],                     # docker compose config --services
      ["", "", true],                          # docker compose up --no-start --no-build web
    ])

    expect {
      Ctree::CLI.run(["create", "wt1", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

    sibling = @work.parent / "wt1"
    override = YAML.safe_load((sibling / "docker-compose.local.ctree.yml").read)
    expect(override["volumes"]["yarn-cache"]).to eq(
      "external" => true, "name" => "src_yarn-cache"
    )
    env_content = (sibling / ".env").read
    expect(env_content).to match(/COMPOSE_FILE=.*docker-compose\.local\.ctree\.yml/)

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "warns when compose_override_file is missing from the worktree and share_volumes is configured" do
    FileUtils.mkdir_p((@work / ".ctree").to_s)
    File.write((@work / ".ctree" / "config.yml").to_s,
               "share_volumes:\n  - yarn-cache\ncompose_override_file: docker-compose.local.ctree.yml\n")
    system("git", "-C", @work.to_s, "add", ".ctree", out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
           out: File::NULL, err: File::NULL)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    expect {
      Ctree::CLI.run(["create", "wt1", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
      .and output(/docker-compose\.local\.ctree\.yml not found in worktree.*yarn-cache/).to_stderr

    system("git", "-C", @work.to_s, "worktree", "remove", "--force",
           (@work.parent / "wt1").to_s, out: File::NULL, err: File::NULL)
  end

  it "warns for each share_volume whose source Docker volume does not exist" do
    FileUtils.mkdir_p((@work / ".ctree").to_s)
    File.write((@work / ".ctree" / "config.yml").to_s,
               "share_volumes:\n  - yarn-cache\n  - missing-vol\ncompose_override_file: docker-compose.local.ctree.yml\n")
    File.write((@work / ".env").to_s,
               "COMPOSE_PROJECT_NAME=src\nCOMPOSE_FILE=docker-compose.yml\nDB_PORT=5432\n")
    File.write((@work / "docker-compose.local.ctree.yml").to_s,
               "services:\n  web:\n    labels: []\n")
    system("git", "-C", @work.to_s, "add", ".", out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
           out: File::NULL, err: File::NULL)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile

    stub_sh(docker_capture3: [
      ["", "", true],                 # docker info
      ["", "", true],                 # docker ps source
      ["", "", true],                 # docker images
      ["src_yarn-cache\n", "", true], # docker volume ls -- yarn-cache exists, missing-vol does not
      ["", "", true],                 # docker volume ls -- pre-existing snapshot
      ["web\n", "", true],            # docker compose config --services
      ["", "", true],                 # docker compose up --no-start --no-build web
    ])

    expect {
      Ctree::CLI.run(["create", "wt1", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
      .and output(/source volume src_missing-vol not found.*missing-vol will not be shared/).to_stderr

    sibling = @work.parent / "wt1"
    override = YAML.safe_load((sibling / "docker-compose.local.ctree.yml").read)
    expect(override["volumes"]["yarn-cache"]).to eq("external" => true, "name" => "src_yarn-cache")
    expect(override["volumes"]).not_to have_key("missing-vol")

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "warns when all share_volumes are absent from Docker and no external references are written" do
    FileUtils.mkdir_p((@work / ".ctree").to_s)
    File.write((@work / ".ctree" / "config.yml").to_s,
               "share_volumes:\n  - yarn-cache\ncompose_override_file: docker-compose.local.ctree.yml\n")
    File.write((@work / ".env").to_s,
               "COMPOSE_PROJECT_NAME=src\nCOMPOSE_FILE=docker-compose.yml\nDB_PORT=5432\n")
    File.write((@work / "docker-compose.local.ctree.yml").to_s,
               "services:\n  web:\n    labels: []\n")
    system("git", "-C", @work.to_s, "add", ".", out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
           out: File::NULL, err: File::NULL)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    expect {
      Ctree::CLI.run(["create", "wt1", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
      .and output(/no source volumes found for share_volumes.*worktree will use its own isolated copies/).to_stderr

    system("git", "-C", @work.to_s, "worktree", "remove", "--force",
           (@work.parent / "wt1").to_s, out: File::NULL, err: File::NULL)
  end

  it "preserves !override and !reset YAML tags in the compose override file" do
    FileUtils.mkdir_p((@work / ".ctree").to_s)
    File.write((@work / ".ctree" / "config.yml").to_s,
               "share_volumes:\n  - yarn-cache\ncompose_override_file: docker-compose.local.ctree.yml\n")
    File.write((@work / ".env").to_s,
               "COMPOSE_PROJECT_NAME=src\nCOMPOSE_FILE=docker-compose.yml\nDB_PORT=5432\n")
    File.write((@work / "docker-compose.local.ctree.yml").to_s,
               "services:\n  web:\n    ports: !override []\n    aliases: !reset []\n")
    system("git", "-C", @work.to_s, "add", ".", out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
           out: File::NULL, err: File::NULL)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile

    stub_sh(docker_capture3: [
      ["", "", true],                          # docker info
      ["", "", true],                          # docker ps source
      ["", "", true],                          # docker images
      ["src_yarn-cache\n", "", true],          # docker volume ls -- source has yarn-cache
      ["", "", true],                          # docker volume ls -- pre-existing snapshot
      ["web\n", "", true],                     # docker compose config --services
      ["", "", true],                          # docker compose up --no-start --no-build web
    ])

    expect {
      Ctree::CLI.run(["create", "wt1", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

    sibling = @work.parent / "wt1"
    override_content = (sibling / "docker-compose.local.ctree.yml").read
    expect(override_content).to include("!override")
    expect(override_content).to include("!reset")
    override_doc = YAML.safe_load(override_content, aliases: true)
    expect(override_doc["volumes"]["yarn-cache"]).to eq(
      "external" => true, "name" => "src_yarn-cache"
    )

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "removes files present in source but not on the target branch" do
    system("git", "checkout", "-q", "-b", "feature-branch", out: File::NULL, err: File::NULL)
    system("git", "checkout", "-q", "master", out: File::NULL, err: File::NULL)
    File.write("extra.rb", "# extra")
    system("git", "add", "extra.rb", out: File::NULL, err: File::NULL)
    system("git", "commit", "-q", "-m", "add extra", out: File::NULL, err: File::NULL)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    expect {
      Ctree::CLI.run(["create", "wt1", "feature-branch"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

    sibling = @work.parent / "wt1"
    expect(sibling / "extra.rb").not_to exist

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "does not clone top-level directories listed in exclude" do
    FileUtils.mkdir_p((@work / ".ctree").to_s)
    File.write((@work / ".ctree" / "config.yml").to_s, "exclude:\n  - node_modules\n")
    File.write((@work / ".gitignore").to_s, "node_modules/\n")
    FileUtils.mkdir_p((@work / "node_modules").to_s)
    File.write((@work / "node_modules" / "package.json").to_s, "{}")
    system("git", "-C", @work.to_s, "add", ".gitignore", ".ctree", out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
           out: File::NULL, err: File::NULL)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    expect {
      Ctree::CLI.run(["create", "wt1", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

    sibling = @work.parent / "wt1"
    expect(sibling / "node_modules").not_to exist
    expect(sibling / ".env").to exist

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "does not clone top-level files listed in exclude" do
    FileUtils.mkdir_p((@work / ".ctree").to_s)
    File.write((@work / ".ctree" / "config.yml").to_s, "exclude:\n  - secrets.yml\n")
    File.write((@work / ".gitignore").to_s, "secrets.yml\n")
    File.write((@work / "secrets.yml").to_s, "api_key: secret")
    system("git", "-C", @work.to_s, "add", ".gitignore", ".ctree", out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
           out: File::NULL, err: File::NULL)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    expect {
      Ctree::CLI.run(["create", "wt1", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

    sibling = @work.parent / "wt1"
    expect(sibling / "secrets.yml").not_to exist
    expect(sibling / ".env").to exist

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "copies update file from source, overwriting the branch version after git checkout" do
    FileUtils.mkdir_p((@work / ".ctree").to_s)
    File.write((@work / ".ctree" / "config.yml").to_s, "update:\n  - lockfile.test\n")
    File.write((@work / "lockfile.test").to_s, "source-version")
    system("git", "-C", @work.to_s, "add", ".ctree", "lockfile.test",
           out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
           out: File::NULL, err: File::NULL)

    system("git", "-C", @work.to_s, "checkout", "-q", "-b", "wt1",
           out: File::NULL, err: File::NULL)
    File.write((@work / "lockfile.test").to_s, "old-version")
    system("git", "-C", @work.to_s, "add", "lockfile.test",
           out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "commit", "-q", "-m", "old lockfile",
           out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "checkout", "-q", "master",
           out: File::NULL, err: File::NULL)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    expect {
      Ctree::CLI.run(["create", "wt1", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

    sibling = @work.parent / "wt1"
    expect((sibling / "lockfile.test").read).to eq("source-version")

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "logs the copied update file with the (create/update) reason" do
    FileUtils.mkdir_p((@work / ".ctree").to_s)
    File.write((@work / ".ctree" / "config.yml").to_s, "update:\n  - lockfile.test\nlog_level: debug\n")
    File.write((@work / "lockfile.test").to_s, "source-version\n")
    system("git", "-C", @work.to_s, "add", ".ctree", "lockfile.test",
           out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
           out: File::NULL, err: File::NULL)

    system("git", "-C", @work.to_s, "checkout", "-q", "-b", "wt1",
           out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "checkout", "-q", "master",
           out: File::NULL, err: File::NULL)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    Dir.mktmpdir do |log_dir|
      log_path = File.join(log_dir, "ctree.log")

      expect {
        Ctree::CLI.run(["create", "wt1", "wt1", "--log-file=#{log_path}"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

      log_output = File.read(log_path)
      expect(log_output).to match(/copied lockfile\.test from source \(create\/update\)$/)
      expect(log_output).not_to match(/from source \(update\)/)
    end

    sibling = @work.parent / "wt1"
    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "logs the copied update directory with the (create/update) reason" do
    FileUtils.mkdir_p((@work / ".ctree").to_s)
    File.write((@work / ".ctree" / "config.yml").to_s, "update:\n  - assets\nlog_level: debug\n")
    FileUtils.mkdir_p((@work / "assets").to_s)
    File.write((@work / "assets" / "a.txt").to_s, "source-version\n")
    system("git", "-C", @work.to_s, "add", ".ctree", "assets",
           out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
           out: File::NULL, err: File::NULL)

    system("git", "-C", @work.to_s, "checkout", "-q", "-b", "wt1",
           out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "checkout", "-q", "master",
           out: File::NULL, err: File::NULL)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    Dir.mktmpdir do |log_dir|
      log_path = File.join(log_dir, "ctree.log")

      expect {
        Ctree::CLI.run(["create", "wt1", "wt1", "--log-file=#{log_path}"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

      log_output = File.read(log_path)
      expect(log_output).to match(/copied assets\/ from source \(create\/update\)$/)
      expect(log_output).not_to match(/from source \(update\)/)
    end

    sibling = @work.parent / "wt1"
    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "fails when the target sibling path already exists" do
    sibling = @work.parent / "wt2"
    FileUtils.mkdir_p(sibling.to_s)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")

    expect {
      Ctree::CLI.run(["create", "wt2", "wt2"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
  ensure
    FileUtils.rm_rf(sibling.to_s) if sibling
  end

  it "creates empty volumes for suffixes listed in empty_volumes without copying" do
    FileUtils.mkdir_p((@work / ".ctree").to_s)
    File.write((@work / ".ctree" / "config.yml").to_s,
               "empty_volumes:\n  - log\nlog_level: debug\n")
    system("git", "-C", @work.to_s, "add", ".ctree",
           out: File::NULL, err: File::NULL)
    system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
           out: File::NULL, err: File::NULL)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: [
      ["", "", true],              # docker info
      ["", "", true],              # docker ps source
      ["", "", true],              # docker images
      ["src_log\n", "", true],    # docker volume ls — source has log volume
      ["", "", true],              # docker volume ls — pre-existing snapshot
      ["web\n", "", true],         # docker compose config --services
      ["", "", true],              # docker compose up --no-start --no-build web
    ])

    expect {
      Ctree::CLI.run(["create", "wt1", "wt1"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
      .and output(/\[empty {2}\].*wt1_log.*\(empty volume\)/).to_stdout

    system("git", "-C", @work.to_s, "worktree", "remove", "--force",
           (@work.parent / "wt1").to_s, out: File::NULL, err: File::NULL)
  end

  # Makes .env gitignored (as it is in real projects) so create's .env edits
  # don't leave unstaged changes that would block git rebase.
  def untrack_env
    File.write(".gitignore", ".env\n")
    system("git", "rm", "-q", "--cached", ".env", out: File::NULL, err: File::NULL)
    system("git", "add", ".gitignore", out: File::NULL, err: File::NULL)
    system("git", "commit", "-q", "-m", "ignore .env", out: File::NULL, err: File::NULL)
  end

  it "offers to rebase a stale existing branch onto master and rebases when accepted" do
    untrack_env
    system("git", "checkout", "-q", "-b", "stale", out: File::NULL, err: File::NULL)
    system("git", "checkout", "-q", "master", out: File::NULL, err: File::NULL)
    File.write("newer.rb", "# newer")
    system("git", "add", "newer.rb", out: File::NULL, err: File::NULL)
    system("git", "commit", "-q", "-m", "advance master", out: File::NULL, err: File::NULL)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line) { |prompt| prompt =~ /rebase/ ? "y" : "n" }
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    expect {
      Ctree::CLI.run(["create", "wt1", "stale"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
      .and output(/branch 'stale' is 1 commit\(s\) behind master/).to_stderr

    sibling = @work.parent / "wt1"
    expect(sibling / "newer.rb").to exist
    expect(`git -C #{sibling} rev-list --count HEAD..master`.strip).to eq("0")

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  it "leaves a stale branch unrebased when the user declines" do
    untrack_env
    system("git", "checkout", "-q", "-b", "stale", out: File::NULL, err: File::NULL)
    system("git", "checkout", "-q", "master", out: File::NULL, err: File::NULL)
    File.write("newer.rb", "# newer")
    system("git", "add", "newer.rb", out: File::NULL, err: File::NULL)
    system("git", "commit", "-q", "-m", "advance master", out: File::NULL, err: File::NULL)

    allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
    allow(Ctree::Prompt).to receive(:read_line).and_return("n")
    stub_clonefile
    stub_sh(docker_capture3: docker_stubs)

    expect {
      Ctree::CLI.run(["create", "wt1", "stale"])
    }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

    sibling = @work.parent / "wt1"
    expect(sibling / "newer.rb").not_to exist
    expect(`git -C #{sibling} rev-list --count HEAD..master`.strip).to eq("1")

    system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
           out: File::NULL, err: File::NULL)
  end

  describe "master branch check" do
    it "does not prompt about master when source is already on master" do
      allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
      allow(Ctree::Prompt).to receive(:read_line).and_return("n")
      expect(Ctree::Prompt).not_to receive(:read_line).with(/master/)
      stub_clonefile
      stub_sh(docker_capture3: docker_stubs)

      expect {
        Ctree::CLI.run(["create", "wt1", "wt1"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

      system("git", "-C", @work.to_s, "worktree", "remove", "--force", (@work.parent / "wt1").to_s,
             out: File::NULL, err: File::NULL)
    end

    it "exits when source is not on master, no uncommitted changes, user declines to switch" do
      system("git", "checkout", "-q", "-b", "feature-x", out: File::NULL, err: File::NULL)
      allow(Ctree::Prompt).to receive(:read_line).and_return("n")

      expect {
        Ctree::CLI.run(["create", "wt1", "wt1"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
    end

    it "exits when source is not on master, with uncommitted changes, user declines to stash and switch" do
      system("git", "checkout", "-q", "-b", "feature-x", out: File::NULL, err: File::NULL)
      File.write(".env", "COMPOSE_PROJECT_NAME=src\nDB_PORT=5432\nDIRTY=true\n")
      allow(Ctree::Prompt).to receive(:read_line).and_return("n")

      expect {
        Ctree::CLI.run(["create", "wt1", "wt1"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
    end

    it "creates without prompting when --force is passed against a dirty, non-master source" do
      system("git", "checkout", "-q", "-b", "feature-x", out: File::NULL, err: File::NULL)
      File.write(".env", "COMPOSE_PROJECT_NAME=src\nDB_PORT=5432\nDIRTY=true\n")
      allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
      expect(Ctree::Prompt).not_to receive(:read_line)
      stub_clonefile
      stub_sh(docker_capture3: docker_stubs)

      expect {
        Ctree::CLI.run(["create", "wt1", "wt1", "--force"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
        .and output(/stashed uncommitted changes/).to_stdout

      current = `git -C #{@work} rev-parse --abbrev-ref HEAD`.strip
      expect(current).to eq("master")
      expect(`git -C #{@work} stash list`.strip).not_to be_empty

      system("git", "-C", @work.to_s, "worktree", "remove", "--force", (@work.parent / "wt1").to_s,
             out: File::NULL, err: File::NULL)
    end

    it "switches source to master and continues when not on master, no uncommitted changes, user accepts" do
      system("git", "checkout", "-q", "-b", "feature-x", out: File::NULL, err: File::NULL)
      allow(Ctree::Prompt).to receive(:read_line) { |prompt| prompt =~ /switch source to master/ ? "y" : "n" }
      allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
      stub_clonefile
      stub_sh(docker_capture3: docker_stubs)

      expect {
        Ctree::CLI.run(["create", "wt1", "wt1"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

      current = `git -C #{@work} rev-parse --abbrev-ref HEAD`.strip
      expect(current).to eq("master")

      system("git", "-C", @work.to_s, "worktree", "remove", "--force", (@work.parent / "wt1").to_s,
             out: File::NULL, err: File::NULL)
    end

    it "stashes uncommitted changes, switches to master, and continues when user accepts" do
      system("git", "checkout", "-q", "-b", "feature-x", out: File::NULL, err: File::NULL)
      File.write(".env", "COMPOSE_PROJECT_NAME=src\nDB_PORT=5432\nDIRTY=true\n")
      allow(Ctree::Prompt).to receive(:read_line) { |prompt| prompt =~ /stash uncommitted changes/ ? "y" : "n" }
      allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
      stub_clonefile
      stub_sh(docker_capture3: docker_stubs)

      expect {
        Ctree::CLI.run(["create", "wt1", "wt1"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

      current = `git -C #{@work} rev-parse --abbrev-ref HEAD`.strip
      expect(current).to eq("master")
      expect(`git -C #{@work} stash list`.strip).not_to be_empty

      system("git", "-C", @work.to_s, "worktree", "remove", "--force", (@work.parent / "wt1").to_s,
             out: File::NULL, err: File::NULL)
    end

    it "accepts --config <path> and uses the custom config for the worktree" do
      FileUtils.mkdir_p((@work / ".ctree").to_s)
      File.write((@work / ".ctree" / "config.yml").to_s, "exclude: []\nupdate_volumes:\n  - something\n")
      File.write((@work / ".gitignore").to_s, "node_modules/\n")
      FileUtils.mkdir_p((@work / "node_modules").to_s)
      File.write((@work / "node_modules" / "package.json").to_s, "{}")
      system("git", "-C", @work.to_s, "add", ".ctree", ".gitignore", out: File::NULL, err: File::NULL)
      system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
             out: File::NULL, err: File::NULL)

      # Write a custom config that excludes node_modules
      custom = @parent / "custom_config.yml"
      File.write(custom.to_s, "exclude:\n  - node_modules\n")

      allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
      allow(Ctree::Prompt).to receive(:read_line).and_return("n")
      stub_clonefile
      stub_sh(docker_capture3: docker_stubs)

      expect {
        Ctree::CLI.run(["create", "wt1", "wt1", "--config", custom.to_s])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

      sibling = @work.parent / "wt1"

      # The custom config was persisted into the worktree
      persisted = sibling / ".ctree" / "config.yml"
      expect(persisted).to exist
      expect(persisted.read).to eq(File.read(custom.to_s))

      # The exclude took effect (node_modules was not cloned)
      expect(sibling / "node_modules").not_to exist

      system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
             out: File::NULL, err: File::NULL)
    end
  end

  describe ".ctree exclusion" do
    it "recreates .ctree/config.yml from source when source has one" do
      FileUtils.mkdir_p((@work / ".ctree").to_s)
      File.write((@work / ".ctree" / "config.yml").to_s,
                 "exclude:\n  - node_modules\nshare_volumes:\n  - gems\n")
      File.write((@work / ".gitignore").to_s, ".ctree/\n")
      system("git", "-C", @work.to_s, "add", ".gitignore", out: File::NULL, err: File::NULL)
      system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
             out: File::NULL, err: File::NULL)

      allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
      allow(Ctree::Prompt).to receive(:read_line).and_return("n")
      stub_clonefile
      stub_sh(docker_capture3: docker_stubs)

      expect {
        Ctree::CLI.run(["create", "wt1", "wt1"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

      sibling = @work.parent / "wt1"
      expect(sibling / ".ctree" / "config.yml").to exist
      expect((sibling / ".ctree" / "config.yml").read).to eq(
        "exclude:\n  - node_modules\nshare_volumes:\n  - gems\n"
      )

      system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
             out: File::NULL, err: File::NULL)
    end

    it "does not clone extra files from source .ctree/ into worktree" do
      FileUtils.mkdir_p((@work / ".ctree").to_s)
      File.write((@work / ".ctree" / "config.yml").to_s, "share_volumes:\n  - gems\n")
      File.write((@work / ".ctree" / "scratch.txt").to_s, "stray file")
      File.write((@work / ".gitignore").to_s, ".ctree/\n")
      system("git", "-C", @work.to_s, "add", ".gitignore", out: File::NULL, err: File::NULL)
      system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
             out: File::NULL, err: File::NULL)

      allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
      allow(Ctree::Prompt).to receive(:read_line).and_return("n")
      stub_clonefile
      stub_sh(docker_capture3: docker_stubs)

      expect {
        Ctree::CLI.run(["create", "wt1", "wt1"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

      sibling = @work.parent / "wt1"
      expect(sibling / ".ctree" / "config.yml").to exist
      expect(sibling / ".ctree" / "scratch.txt").not_to exist

      system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
             out: File::NULL, err: File::NULL)
    end

    it "creates no .ctree/ in worktree when source has none" do
      allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
      allow(Ctree::Prompt).to receive(:read_line).and_return("n")
      stub_clonefile
      stub_sh(docker_capture3: docker_stubs)

      expect {
        Ctree::CLI.run(["create", "wt1", "wt1"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

      sibling = @work.parent / "wt1"
      expect(sibling / ".ctree").not_to exist

      system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
             out: File::NULL, err: File::NULL)
    end

    it "accepts exclude: [.ctree] as a harmless no-op" do
      FileUtils.mkdir_p((@work / ".ctree").to_s)
      File.write((@work / ".ctree" / "config.yml").to_s,
                 "exclude:\n  - .ctree\nshare_volumes:\n  - gems\n")
      File.write((@work / ".gitignore").to_s, ".ctree/\n")
      system("git", "-C", @work.to_s, "add", ".gitignore", out: File::NULL, err: File::NULL)
      system("git", "-C", @work.to_s, "commit", "-q", "--amend", "--no-edit",
             out: File::NULL, err: File::NULL)

      allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
      allow(Ctree::Prompt).to receive(:read_line).and_return("n")
      stub_clonefile
      stub_sh(docker_capture3: docker_stubs)

      expect {
        Ctree::CLI.run(["create", "wt1", "wt1"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

      sibling = @work.parent / "wt1"
      expect(sibling / ".ctree" / "config.yml").to exist
      expect((sibling / ".ctree" / "config.yml").read).to eq(
        "exclude:\n  - .ctree\nshare_volumes:\n  - gems\n"
      )

      system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
             out: File::NULL, err: File::NULL)
    end

    it "does not write create summary block to the log file" do
      FileUtils.mkdir_p((@work / ".ctree").to_s)
      File.write((@work / ".ctree" / "config.yml").to_s, "log_level: debug\n")

      allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
      allow(Ctree::Prompt).to receive(:read_line).and_return("n")
      stub_clonefile
      stub_sh(docker_capture3: docker_stubs)

      Dir.mktmpdir do |log_dir|
        log_path = File.join(log_dir, "ctree.log")
        expect {
          Ctree::CLI.run(["create", "wt1", "wt1", "--log-file=#{log_path}"])
        }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

        expect(File.read(log_path)).not_to match(/=== create summary ===/)
      ensure
        Ctree::LogFile.reset!
      end
    end

    it "starts the log file with a creating-worktree line" do
      allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
      allow(Ctree::Prompt).to receive(:read_line).and_return("n")
      stub_clonefile
      stub_sh(docker_capture3: docker_stubs)

      Dir.mktmpdir do |log_dir|
        log_path = File.join(log_dir, "ctree.log")

        expect {
          Ctree::CLI.run(["create", "wt1", "wt1", "--log-file=#{log_path}"])
        }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

        first_line = File.read(log_path).lines.first
        expect(first_line).to match(/\A\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\] creating worktree wt1 from src$/)
      ensure
        Ctree::LogFile.reset!
      end
    end

    it "logs env var writes with a leading verb instead of an action in parentheses" do
      allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
      allow(Ctree::Prompt).to receive(:read_line).and_return("n")
      stub_clonefile
      stub_sh(docker_capture3: docker_stubs)

      Dir.mktmpdir do |log_dir|
        log_path = File.join(log_dir, "ctree.log")

        expect {
          Ctree::CLI.run(["create", "wt1", "wt1", "--log-file=#{log_path}"])
        }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

        log_output = File.read(log_path)
        expect(log_output).to match(/updated COMPOSE_PROJECT_NAME=wt1 in .*\.env$/)
        expect(log_output).to match(/added HOST_NAME=wt1 in .*\.env$/)
        expect(log_output).to match(/unchanged DB_PORT=5432 in .*\.env$/)
        expect(log_output).not_to match(/\(replaced\)|\(appended\)|\(kept\)/)
      ensure
        Ctree::LogFile.reset!
      end
    end
  end

  describe "optional branch (placeholder selection)" do
    def docker_and_prompt_stubs
      allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
      allow(Ctree::Prompt).to receive(:read_line).and_return("n")
      stub_clonefile
      stub_sh(docker_capture3: docker_stubs)
    end

    it "reuses an available placeholder branch when no branch is given" do
      system("git", "checkout", "-q", "-b", "FREE-001", "master", out: File::NULL, err: File::NULL)
      system("git", "checkout", "-q", "-b", "FREE-002", "master", out: File::NULL, err: File::NULL)
      system("git", "checkout", "-q", "master", out: File::NULL, err: File::NULL)
      other = @parent / "other-wt"
      system("git", "worktree", "add", "--quiet", other.to_s, "FREE-001",
             out: File::NULL, err: File::NULL)

      docker_and_prompt_stubs

      expect {
        Ctree::CLI.run(["create", "wt1"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
        .and output(/using free placeholder branch FREE-002/).to_stdout

      sibling = @work.parent / "wt1"
      expect(`git -C #{sibling} rev-parse --abbrev-ref HEAD`.strip).to eq("FREE-002")
      expect((sibling / ".env").read).to include("COMPOSE_PROJECT_NAME=wt1")

      system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
             out: File::NULL, err: File::NULL)
      system("git", "-C", @work.to_s, "worktree", "remove", "--force", other.to_s,
             out: File::NULL, err: File::NULL)
    end

    it "creates the next sequential placeholder, filling gaps" do
      system("git", "checkout", "-q", "-b", "FREE-001", "master", out: File::NULL, err: File::NULL)
      system("git", "checkout", "-q", "-b", "FREE-003", "master", out: File::NULL, err: File::NULL)
      # Pollute FREE-003 so the selector skips it and the gap-filling path runs.
      File.write("pollution.txt", "x\n")
      system("git", "add", "pollution.txt", out: File::NULL, err: File::NULL)
      system("git", "commit", "-q", "-m", "pollute", out: File::NULL, err: File::NULL)
      system("git", "checkout", "-q", "master", out: File::NULL, err: File::NULL)
      other = @parent / "other-wt"
      system("git", "worktree", "add", "--quiet", other.to_s, "FREE-001",
             out: File::NULL, err: File::NULL)

      docker_and_prompt_stubs

      expect {
        Ctree::CLI.run(["create", "wt1"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
        .and output(/no free placeholder available; creating FREE-002 from master/).to_stdout

      sibling = @work.parent / "wt1"
      expect(`git -C #{sibling} rev-parse --abbrev-ref HEAD`.strip).to eq("FREE-002")

      system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
             out: File::NULL, err: File::NULL)
      system("git", "-C", @work.to_s, "worktree", "remove", "--force", other.to_s,
             out: File::NULL, err: File::NULL)
    end

    it "skips a polluted placeholder and picks the next clean one" do
      system("git", "checkout", "-q", "-b", "FREE-001", "master", out: File::NULL, err: File::NULL)
      File.write("junk.txt", "junk\n")
      system("git", "add", "junk.txt", out: File::NULL, err: File::NULL)
      system("git", "commit", "-q", "-m", "pollute", out: File::NULL, err: File::NULL)
      system("git", "checkout", "-q", "master", out: File::NULL, err: File::NULL)
      system("git", "checkout", "-q", "-b", "FREE-002", "master", out: File::NULL, err: File::NULL)
      system("git", "checkout", "-q", "master", out: File::NULL, err: File::NULL)

      docker_and_prompt_stubs

      expect {
        Ctree::CLI.run(["create", "wt1"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
        .and output(/skipping FREE-001: 1 commit not on master/).to_stderr
        .and output(/using free placeholder branch FREE-002/).to_stdout

      sibling = @work.parent / "wt1"
      expect(`git -C #{sibling} rev-parse --abbrev-ref HEAD`.strip).to eq("FREE-002")

      system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
             out: File::NULL, err: File::NULL)
    end

    it "creates a new placeholder when all existing ones are occupied" do
      system("git", "checkout", "-q", "-b", "FREE-001", "master", out: File::NULL, err: File::NULL)
      system("git", "checkout", "-q", "master", out: File::NULL, err: File::NULL)
      other = @parent / "other-wt"
      system("git", "worktree", "add", "--quiet", other.to_s, "FREE-001",
             out: File::NULL, err: File::NULL)

      docker_and_prompt_stubs

      expect {
        Ctree::CLI.run(["create", "wt1"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
        .and output(/no free placeholder available; creating FREE-002 from master/).to_stdout

      sibling = @work.parent / "wt1"
      expect(`git -C #{sibling} rev-parse --abbrev-ref HEAD`.strip).to eq("FREE-002")

      system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
             out: File::NULL, err: File::NULL)
      system("git", "-C", @work.to_s, "worktree", "remove", "--force", other.to_s,
             out: File::NULL, err: File::NULL)
    end

    it "dies when free_branch_prefix is empty and no branch is given" do
      FileUtils.mkdir_p((@work / ".ctree").to_s)
      File.write((@work / ".ctree" / "config.yml").to_s, "free_branch_prefix: \"\"\n")

      expect {
        Ctree::CLI.run(["create", "wt1"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        .and output(/pass a branch name/).to_stderr
    end

    it "leaves the placeholder pool untouched when an explicit branch is given" do
      system("git", "checkout", "-q", "-b", "FREE-001", "master", out: File::NULL, err: File::NULL)
      system("git", "checkout", "-q", "master", out: File::NULL, err: File::NULL)

      docker_and_prompt_stubs

      expect {
        Ctree::CLI.run(["create", "wt1", "my-branch"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }

      sibling = @work.parent / "wt1"
      expect(`git -C #{sibling} rev-parse --abbrev-ref HEAD`.strip).to eq("my-branch")
      branches = `git -C #{@work} branch --list`.lines.map(&:strip)
      expect(branches).to include("FREE-001")
      expect(branches).not_to include("FREE-002")

      system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
             out: File::NULL, err: File::NULL)
    end

    it "silently rebases a stale-behind placeholder without prompting" do
      untrack_env
      system("git", "checkout", "-q", "-b", "FREE-001", "master", out: File::NULL, err: File::NULL)
      system("git", "checkout", "-q", "master", out: File::NULL, err: File::NULL)
      File.write("newer.rb", "# newer\n")
      system("git", "add", "newer.rb", out: File::NULL, err: File::NULL)
      system("git", "commit", "-q", "-m", "advance master", out: File::NULL, err: File::NULL)

      allow(Ctree::Prompt).to receive(:for_env_var_change) { |_key, value| value }
      allow(Ctree::Prompt).to receive(:read_line).and_return("n")
      expect(Ctree::Prompt).not_to receive(:read_line).with(/rebase/)
      stub_clonefile
      stub_sh(docker_capture3: docker_stubs)

      expect {
        Ctree::CLI.run(["create", "wt1"])
      }.to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
        .and output(/rebased FREE-001 onto master/).to_stdout

      sibling = @work.parent / "wt1"
      expect(sibling / "newer.rb").to exist
      expect(`git -C #{sibling} rev-list --count HEAD..master`.strip).to eq("0")

      system("git", "-C", @work.to_s, "worktree", "remove", "--force", sibling.to_s,
             out: File::NULL, err: File::NULL)
    end
  end
end
