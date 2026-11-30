# frozen_string_literal: true

RSpec.describe Ctree::Free do
  describe ".first_available_branch" do
    it "returns the first sorted branch not in the occupied set" do
      result = described_class.first_available_branch(
        ["FREE-001", "FREE-002", "FREE-003"],
        Set["FREE-001", "FREE-003"]
      )
      expect(result).to eq("FREE-002")
    end

    it "returns nil when all branches are occupied" do
      result = described_class.first_available_branch(
        ["FREE-001", "FREE-002"],
        Set["FREE-001", "FREE-002"]
      )
      expect(result).to be_nil
    end

    it "returns nil when all_free is empty" do
      expect(described_class.first_available_branch([], Set[])).to be_nil
    end

    it "returns the lowest sorted branch when multiple are available" do
      result = described_class.first_available_branch(
        ["FREE-003", "FREE-001", "FREE-002"],
        Set[]
      )
      expect(result).to eq("FREE-001")
    end

    it "skips candidates the block rejects" do
      result = described_class.first_available_branch(%w[FREE-001 FREE-002 FREE-003], Set[]) { |b| b != "FREE-001" }
      expect(result).to eq("FREE-002")
    end

    it "does not yield occupied branches to the block" do
      yielded = []
      described_class.first_available_branch(%w[FREE-001 FREE-002], Set["FREE-001"]) { |b| yielded << b }
      expect(yielded).to eq(["FREE-002"])
    end

    it "returns nil when the block rejects every candidate" do
      expect(described_class.first_available_branch(%w[FREE-001], Set[]) { false }).to be_nil
    end
  end

  describe ".commits_ahead" do
    it "returns the rev-list count for default branch" do
      allow(Ctree::Sh).to receive(:capture3)
        .with("git", "-C", "/src", "rev-list", "--count", "master..FREE-001")
        .and_return(["3\n", "", fake_status(true)])
      expect(described_class.commits_ahead("/src", "master", "FREE-001")).to eq(3)
    end

    it "dies when rev-list fails" do
      allow(Ctree::Sh).to receive(:capture3)
        .and_return(["", "bad revision", fake_status(false)])
      expect { described_class.commits_ahead("/src", "master", "FREE-001") }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        .and output(/git rev-list master\.\.FREE-001 failed: bad revision/).to_stderr
    end
  end

  describe ".next_sequential_branch" do
    it "returns FREE-001 when no numeric branches exist" do
      expect(described_class.next_sequential_branch("FREE-", [])).to eq("FREE-001")
    end

    it "fills the first gap: FREE-001 and FREE-003 exist -> FREE-002" do
      expect(described_class.next_sequential_branch("FREE-", ["FREE-001", "FREE-003"])).to eq("FREE-002")
    end

    it "uses max+1 when no gaps: FREE-001 and FREE-002 exist -> FREE-003" do
      expect(described_class.next_sequential_branch("FREE-", ["FREE-001", "FREE-002"])).to eq("FREE-003")
    end

    it "handles max=999 with no gaps -> FREE-1000" do
      branches = (1..999).map { |n| "FREE-#{n.to_s.rjust(3, "0")}" }
      expect(described_class.next_sequential_branch("FREE-", branches)).to eq("FREE-1000")
    end

    it "ignores non-numeric free branches" do
      expect(described_class.next_sequential_branch("FREE-", ["FREE-main", "FREE-experiment"])).to eq("FREE-001")
    end
  end

  describe ".run" do
    around do |ex|
      Dir.mktmpdir do |src|
        Dir.mktmpdir do |tgt|
          @source = Pathname.new(src).realpath
          @target = Pathname.new(tgt).realpath
          Dir.chdir(@target.to_s) { ex.run }
        end
      end
    end

    # Stubs all git calls. checkout calls fall through to the else clause
    # (returning success) so have_received can assert them after.
    def stub_run(branches_output: "", porcelain: "")
      allow(Ctree::Git).to receive(:detect_default_branch).and_return("master")
      allow(Ctree::Config).to receive(:load).and_return(
        Ctree::Config.defaults.merge(free_branch_prefix: "FREE-")
      )
      allow(Ctree::Sh).to receive(:capture3) do |*cmd|
        case [cmd[3], cmd[4]]
        when ["rev-parse", "--show-toplevel"]
          [@target.to_s, "", fake_status(true)]
        when ["rev-parse", "--git-common-dir"]
          [(@source / ".git").to_s, "", fake_status(true)]
        when ["branch", "--list"]
          [branches_output, "", fake_status(true)]
        when ["worktree", "list"]
          [porcelain, "", fake_status(true)]
        else
          ["", "", fake_status(true)]
        end
      end
    end

    def stub_ahead(branch, count, default: "master")
      allow(Ctree::Sh).to receive(:capture3)
        .with("git", "-C", @source.to_s, "rev-list", "--count", "#{default}..#{branch}")
        .and_return(["#{count}\n", "", fake_status(true)])
    end

    it "exits early when already on a free branch" do
      stub_run
      allow(Ctree::Sh).to receive(:capture3)
        .with("git", "-C", @target.to_s, "rev-parse", "--abbrev-ref", "HEAD")
        .and_return(["FREE-005", "", fake_status(true)])
      expect { described_class.run }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
        .and output(/already on a free branch \(FREE-005\)/).to_stdout
      expect(Ctree::Sh).not_to have_received(:capture3)
        .with("git", "-C", @target.to_s, "checkout", anything)
    end

    it "warns when the current free branch has commits the default branch lacks" do
      stub_run
      allow(Ctree::Sh).to receive(:capture3)
        .with("git", "-C", @target.to_s, "rev-parse", "--abbrev-ref", "HEAD")
        .and_return(["FREE-005", "", fake_status(true)])
      stub_ahead("FREE-005", 1)
      expect { described_class.run }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(0) }
        .and output(/FREE-005 has 1 commit not on master/).to_stderr
    end
    it "does not warn when the current free branch is clean" do
      stub_run
      allow(Ctree::Sh).to receive(:capture3)
        .with("git", "-C", @target.to_s, "rev-parse", "--abbrev-ref", "HEAD")
        .and_return(["FREE-005", "", fake_status(true)])
      stub_ahead("FREE-005", 0)
      expect { described_class.run }
        .to raise_error(SystemExit).and output(/nothing to do/).to_stdout
    end
    it "proceeds normally when the current branch does not match the free prefix" do
      stub_run(
        branches_output: "  FREE-001\n  FREE-002\n",
        porcelain: "worktree /src/example\nHEAD abc\nbranch refs/heads/FREE-001\n\n"
      )
      allow(Ctree::Sh).to receive(:capture3)
        .with("git", "-C", @target.to_s, "rev-parse", "--abbrev-ref", "HEAD")
        .and_return(["CTR-026", "", fake_status(true)])
      described_class.run
      expect(Ctree::Sh).to have_received(:capture3)
        .with("git", "-C", @target.to_s, "checkout", "FREE-002")
    end

    it "checks out the first available free branch" do
      stub_run(
        branches_output: "  FREE-001\n  FREE-002\n",
        porcelain: "worktree /src/example\nHEAD abc\nbranch refs/heads/FREE-001\n\n"
      )
      described_class.run
      expect(Ctree::Sh).to have_received(:capture3)
        .with("git", "-C", @target.to_s, "checkout", "FREE-002")
    end

    it "logs the checked-out branch before the rebase step" do
      stub_run(
        branches_output: "  FREE-001\n  FREE-002\n",
        porcelain: "worktree /src/example\nHEAD abc\nbranch refs/heads/FREE-001\n\n"
      )
      expect { described_class.run }
        .to output(/checked out FREE-002.*already up to date with master/m).to_stdout
    end

    it "strips + prefix from branches checked out in other worktrees" do
      stub_run(
        branches_output: "+ FREE-001\n  FREE-002\n",
        porcelain: "worktree /src/example\nHEAD abc\nbranch refs/heads/FREE-001\n\n"
      )
      described_class.run
      expect(Ctree::Sh).to have_received(:capture3)
        .with("git", "-C", @target.to_s, "checkout", "FREE-002")
    end

    it "creates and checks out next sequential branch when all are occupied" do
      stub_run(
        branches_output: "  FREE-001\n",
        porcelain: "worktree /src/example\nHEAD abc\nbranch refs/heads/FREE-001\n\n"
      )
      described_class.run
      expect(Ctree::Sh).to have_received(:capture3)
        .with("git", "-C", @target.to_s, "checkout", "--no-track", "-b", "FREE-002", "master")
    end

    it "creates FREE-001 when no free branches exist at all" do
      stub_run(branches_output: "", porcelain: "")
      described_class.run
      expect(Ctree::Sh).to have_received(:capture3)
        .with("git", "-C", @target.to_s, "checkout", "--no-track", "-b", "FREE-001", "master")
    end

    it "creates the new placeholder from the default branch, not from HEAD" do
      stub_run(branches_output: "  FREE-001\n",
               porcelain: "worktree /src/example\nHEAD abc\nbranch refs/heads/FREE-001\n\n")
      described_class.run
      expect(Ctree::Sh).to have_received(:capture3)
        .with("git", "-C", @target.to_s, "checkout", "--no-track", "-b", "FREE-002", "master")
      expect(Ctree::Sh).not_to have_received(:capture3)
        .with("git", "-C", @target.to_s, "checkout", "-b", anything)
    end

    it "uses the detected default branch as the start point" do
      stub_run(branches_output: "", porcelain: "")
      allow(Ctree::Git).to receive(:detect_default_branch).and_return("main")
      described_class.run
      expect(Ctree::Sh).to have_received(:capture3)
        .with("git", "-C", @target.to_s, "checkout", "--no-track", "-b", "FREE-001", "main")
    end

    it "skips a placeholder that has commits ahead of the default branch" do
      stub_run(branches_output: "  FREE-001\n  FREE-002\n", porcelain: "")
      stub_ahead("FREE-001", 2)
      expect { described_class.run }
        .to output(/skipping FREE-001: 2 commits not on master/).to_stderr
      expect(Ctree::Sh).to have_received(:capture3)
        .with("git", "-C", @target.to_s, "checkout", "FREE-002")
    end

    it "uses the singular for one commit" do
      stub_run(branches_output: "  FREE-001\n  FREE-002\n", porcelain: "")
      stub_ahead("FREE-001", 1)
      expect { described_class.run }.to output(/FREE-001: 1 commit not on master/).to_stderr
    end

    it "creates a new placeholder when every free branch has commits ahead" do
      stub_run(branches_output: "  FREE-001\n", porcelain: "")
      stub_ahead("FREE-001", 1)
      described_class.run
      expect(Ctree::Sh).to have_received(:capture3)
        .with("git", "-C", @target.to_s, "checkout", "--no-track", "-b", "FREE-002", "master")
    end

    it "never reuses the name of a skipped placeholder" do
      stub_run(branches_output: "  FREE-001\n  FREE-002\n", porcelain: "")
      stub_ahead("FREE-001", 1)
      stub_ahead("FREE-002", 1)
      described_class.run
      expect(Ctree::Sh).to have_received(:capture3)
        .with("git", "-C", @target.to_s, "checkout", "--no-track", "-b", "FREE-003", "master")
    end

    it "does not check occupied placeholders for commits" do
      stub_run(branches_output: "  FREE-001\n  FREE-002\n",
               porcelain: "worktree /src/example\nHEAD abc\nbranch refs/heads/FREE-001\n\n")
      described_class.run
      expect(Ctree::Sh).not_to have_received(:capture3)
        .with("git", "-C", @source.to_s, "rev-list", "--count", "master..FREE-001")
    end

    it "dies when git checkout of the new placeholder fails" do
      stub_run(branches_output: "", porcelain: "")
      allow(Ctree::Sh).to receive(:capture3)
        .with("git", "-C", @target.to_s, "checkout", "--no-track", "-b", "FREE-001", "master")
        .and_return(["", "local changes would be overwritten", fake_status(false)])
      expect { described_class.run }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        .and output(/git checkout -b FREE-001 failed: local changes would be overwritten/).to_stderr
    end

    it "reports the freed branch is already up to date when master is an ancestor" do
      stub_run(
        branches_output: "  FREE-001\n  FREE-002\n",
        porcelain: "worktree /src/example\nHEAD abc\nbranch refs/heads/FREE-001\n\n"
      )
      expect { described_class.run }.to output(/FREE-002 already up to date with master/).to_stdout
      expect(Ctree::Sh).not_to have_received(:capture3)
        .with("git", "-C", @target.to_s, "rebase", "master")
    end

    it "rebases the freed branch onto master when it is behind" do
      stub_run(
        branches_output: "  FREE-001\n  FREE-002\n",
        porcelain: "worktree /src/example\nHEAD abc\nbranch refs/heads/FREE-001\n\n"
      )
      allow(Ctree::Sh).to receive(:capture3)
        .with("git", "-C", @target.to_s, "merge-base", "--is-ancestor", "master", "HEAD")
        .and_return(["", "", fake_status(false)])
      allow(Ctree::Sh).to receive(:capture3)
        .with("git", "-C", @target.to_s, "rebase", "master")
        .and_return(["", "", fake_status(true)])
      expect { described_class.run }.to output(/rebased FREE-002 onto master/).to_stdout
      expect(Ctree::Sh).to have_received(:capture3)
        .with("git", "-C", @target.to_s, "rebase", "master")
    end

    it "aborts the rebase and dies when the freed branch conflicts with master" do
      stub_run(
        branches_output: "  FREE-001\n  FREE-002\n",
        porcelain: "worktree /src/example\nHEAD abc\nbranch refs/heads/FREE-001\n\n"
      )
      allow(Ctree::Sh).to receive(:capture3)
        .with("git", "-C", @target.to_s, "merge-base", "--is-ancestor", "master", "HEAD")
        .and_return(["", "", fake_status(false)])
      allow(Ctree::Sh).to receive(:capture3)
        .with("git", "-C", @target.to_s, "rebase", "master")
        .and_return(["", "conflict", fake_status(false)])
      allow(Ctree::Sh).to receive(:capture3)
        .with("git", "-C", @target.to_s, "rebase", "--abort")
        .and_return(["", "", fake_status(true)])
      expect { described_class.run }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        .and output(/rebase conflict/).to_stderr
      expect(Ctree::Sh).to have_received(:capture3)
        .with("git", "-C", @target.to_s, "rebase", "--abort")
    end

    it "dies when run from the source repo" do
      allow(Ctree::Sh).to receive(:capture3) do |*cmd|
        case [cmd[3], cmd[4]]
        when ["rev-parse", "--show-toplevel"] then [@source.to_s, "", fake_status(true)]
        when ["rev-parse", "--git-common-dir"] then [(@source / ".git").to_s, "", fake_status(true)]
        else raise "unexpected: #{cmd.inspect}"
        end
      end
      Dir.chdir(@source.to_s) do
        expect { described_class.run }
          .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
          .and output(/source project/).to_stderr
      end
    end
  end
end
