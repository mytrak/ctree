RSpec.describe "Ctree::Free with real git" do
  def git(dir, *args)
    out, err, st = Open3.capture3("git", "-C", dir.to_s, *args)
    raise "git #{args.join(" ")} failed: #{err}" unless st.success?
    out.strip
  end

  def commit_file(dir, name, content, message)
    File.write(File.join(dir.to_s, name), content)
    git(dir, "add", name)
    git(dir, "commit", "-q", "-m", message)
  end

  around do |ex|
    Dir.mktmpdir do |tmp|
      root = Pathname.new(tmp).realpath
      @source = root / "src"
      @target = root / "wt1"
      FileUtils.mkdir_p(@source.to_s)
      git(@source, "init", "-q", "-b", "master")
      git(@source, "config", "user.email", "test@example.com")
      git(@source, "config", "user.name", "Test")
      git(@source, "config", "commit.gpgsign", "false")
      commit_file(@source, "a.txt", "base\n", "base")
      git(@source, "worktree", "add", "-q", "-b", "TICKET-1", @target.to_s)
      Dir.chdir(@target.to_s) { ex.run }
    end
  end

  it "creates the placeholder from master and leaves the ticket branch intact" do
    commit_file(@target, "a.txt", "ticket\n", "ticket work")
    commit_file(@source, "a.txt", "master change\n", "master change")
    Ctree::Free.run
    expect(git(@target, "rev-parse", "--abbrev-ref", "HEAD")).to eq("FREE-001")
    expect(git(@target, "rev-list", "--count", "master..HEAD")).to eq("0")
    expect(git(@target, "rev-parse", "HEAD")).to eq(git(@target, "rev-parse", "master"))
    expect(git(@source, "rev-list", "--count", "master..TICKET-1")).to eq("1")
  end

  it "does not set master as the upstream of the new placeholder" do
    Ctree::Free.run
    _, _, st = Open3.capture3("git", "-C", @target.to_s, "rev-parse", "--abbrev-ref", "FREE-001@{upstream}")
    expect(st.success?).to be(false)
  end

  it "reuses an existing placeholder that matches master" do
    git(@source, "branch", "FREE-001", "master")
    Ctree::Free.run
    expect(git(@target, "rev-parse", "--abbrev-ref", "HEAD")).to eq("FREE-001")
  end

  it "fast-forwards a reused placeholder that is behind master" do
    git(@source, "branch", "FREE-001", "master")
    commit_file(@source, "b.txt", "new\n", "master moves on")
    Ctree::Free.run
    expect(git(@target, "rev-parse", "HEAD")).to eq(git(@target, "rev-parse", "master"))
  end

  it "skips a contaminated placeholder and leaves it untouched" do
    commit_file(@target, "a.txt", "ticket\n", "ticket work")
    git(@source, "branch", "FREE-001", "TICKET-1")
    before = git(@source, "rev-parse", "FREE-001")
    expect { Ctree::Free.run }.to output(/skipping FREE-001: 1 commit not on master/).to_stderr
    expect(git(@target, "rev-parse", "--abbrev-ref", "HEAD")).to eq("FREE-002")
    expect(git(@source, "rev-parse", "FREE-001")).to eq(before)
  end

  it "warns, without changing anything, when already on a polluted placeholder" do
    commit_file(@target, "a.txt", "ticket\n", "ticket work")
    git(@source, "branch", "-m", "TICKET-1", "FREE-001")
    before = git(@target, "rev-parse", "HEAD")
    expect { Ctree::Free.run }
      .to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
      .and output(/FREE-001 has 1 commit not on master/).to_stderr
    expect(git(@target, "rev-parse", "HEAD")).to eq(before)
  end
end
