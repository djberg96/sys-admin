# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Sys::Admin, :darwin do
  describe 'Darwin lastlogx parsing' do
    it 'preserves microsecond login_time and reads line and host' do
      allow(described_class).to receive(:getlastlogxbyname) do |_name, struct|
        struct[:ll_tv][:tv_sec] = 1_700_000_000
        struct[:ll_tv][:tv_usec] = 123_456
        struct[:ll_line].to_ptr.write_string('ttys001')
        struct[:ll_host].to_ptr.write_string('example.org')
        struct.pointer
      end
      user = described_class.get_user('nobody')

      expect([user.login_time, user.login_device, user.login_host])
        .to eq([Time.at(1_700_000_000, 123_456), 'ttys001', 'example.org'])
    end

    it 'normalizes empty line and host strings to nil' do
      allow(described_class).to receive(:getlastlogxbyname) do |_name, struct|
        struct[:ll_tv][:tv_sec] = 1_700_000_000
        struct[:ll_tv][:tv_usec] = 0
        struct.pointer
      end
      user = described_class.get_user('nobody')

      expect([user.login_time, user.login_device, user.login_host])
        .to eq([Time.at(1_700_000_000), nil, nil])
    end

    it 'returns nil login fields when getlastlogxbyname returns NULL' do
      allow(described_class).to receive(:getlastlogxbyname).and_return(FFI::Pointer::NULL)

      user = described_class.get_user('nobody')
      expect(user.login_time).to be_nil
      expect(user.login_device).to be_nil
      expect(user.login_host).to be_nil
    end

    it 'skips lastlog lookup when lastlog: false is passed to get_user' do
      allow(described_class).to receive(:getlastlogxbyname)

      user = described_class.get_user('nobody', :lastlog => false)
      expect(user.login_time).to be_nil
      expect(described_class).not_to have_received(:getlastlogxbyname)
    end

    it 'skips lastlog lookup in get_login' do
      allow(described_class).to receive(:getlastlogxbyname)

      expect(described_class.get_login).to be_a(String)
      expect(described_class).not_to have_received(:getlastlogxbyname)
    end
  end

  describe 'Darwin single-pass wtmp lastlog collection' do
    def build_utmpx(attrs)
      entry = described_class.const_get(:UtmpxStruct).new
      entry[:ut_type] = attrs[:type]
      entry[:ut_user].to_ptr.write_string(attrs[:user])
      entry[:ut_line].to_ptr.write_string(attrs[:line])
      entry[:ut_host].to_ptr.write_string(attrs[:host])
      entry[:ut_tv][:tv_sec] = attrs[:sec]
      entry[:ut_tv][:tv_usec] = attrs.fetch(:usec, 0)
      entry
    end

    let(:older_entry) do
      build_utmpx(:type => 7, :user => 'alice', :line => 'ttys001', :host => 'old', :sec => 1_700_000_000)
    end
    let(:newer_entry) do
      build_utmpx(:type => 7, :user => 'alice', :line => 'ttys002', :host => 'new', :sec => 1_700_000_100, :usec => 500)
    end
    let(:dead_entry) do
      build_utmpx(:type => 8, :user => 'alice', :line => 'ttys003', :host => 'dead', :sec => 1_700_000_200)
    end

    before do
      allow(described_class).to receive(:setutxent_wtmp)
      allow(described_class).to receive(:endutxent_wtmp)
    end

    it 'picks the latest USER_PROCESS entry per user and ignores other types' do
      ptrs = [older_entry.pointer, newer_entry.pointer, dead_entry.pointer, FFI::Pointer::NULL]
      allow(described_class).to receive(:getutxent_wtmp).and_return(*ptrs)

      expect(described_class.send(:get_all_lastlog_info)['alice'])
        .to eq(:time => Time.at(1_700_000_100, 500), :line => 'ttys002', :host => 'new')
      expect(described_class).to have_received(:setutxent_wtmp).with(0)
      expect(described_class).to have_received(:endutxent_wtmp)
    end

    it 'normalizes empty wtmp line and host strings to nil' do
      entry = build_utmpx(:type => 7, :user => 'alice', :line => '', :host => '', :sec => 1_700_000_000)
      allow(described_class).to receive(:getutxent_wtmp).and_return(entry.pointer, FFI::Pointer::NULL)

      expect(described_class.send(:get_all_lastlog_info)['alice'])
        .to eq(:time => Time.at(1_700_000_000), :line => nil, :host => nil)
    end

    it 'uses a single wtmp pass instead of per-user getlastlogxbyname calls in users' do
      entry = build_utmpx(:type => 7, :user => 'nobody', :line => 'ttys009', :host => 'h1', :sec => 1_700_000_050)
      allow(described_class).to receive(:getutxent_wtmp).and_return(entry.pointer, FFI::Pointer::NULL)
      allow(described_class).to receive(:getlastlogxbyname)

      nobody = described_class.users.find { |u| u.name == 'nobody' }
      expect(nobody.login_time).to eq(Time.at(1_700_000_050))
      expect(nobody.login_device).to eq('ttys009')
      expect(described_class).not_to have_received(:getlastlogxbyname)
    end

    it 'skips wtmp scan when users(:lastlog => false) is called' do
      described_class.users(:lastlog => false)
      expect(described_class).not_to have_received(:setutxent_wtmp)
    end
  end

  describe 'Darwin FFI struct layouts, privacy, and unsigned IDs' do
    it 'matches macOS 64-bit struct sizes and offsets' do
      tv  = described_class.const_get(:Timeval)
      llx = described_class.const_get(:LastlogxStruct)
      pwd = described_class.const_get(:PasswdStruct)
      grp = described_class.const_get(:GroupStruct)

      expect([tv.size, tv.offset_of(:tv_usec)]).to eq([16, 8])
      expect([llx.size, llx.offset_of(:ll_line), llx.offset_of(:ll_host)]).to eq([304, 16, 48])
      expect([pwd.size, pwd.offset_of(:pw_change), pwd.offset_of(:pw_expire)]).to eq([72, 24, 64])
      expect([grp.size, grp.offset_of(:gr_gid), grp.offset_of(:gr_mem)]).to eq([32, 16, 24])
    end

    it 'matches macOS 64-bit utmpx struct size and offsets' do
      ux = described_class.const_get(:UtmpxStruct)

      expect(ux.size).to eq(640)
      expect([ux.offset_of(:ut_id), ux.offset_of(:ut_line), ux.offset_of(:ut_pid)]).to eq([256, 260, 292])
      expect([ux.offset_of(:ut_type), ux.offset_of(:ut_tv), ux.offset_of(:ut_host), ux.offset_of(:ut_pad)])
        .to eq([296, 304, 320, 576])
    end

    it 'keeps Darwin lastlog FFI helpers private' do
      public_methods = described_class.methods(false)
      expect(public_methods).not_to include(:getlastlogxbyname, :setutxent_wtmp, :getutxent_wtmp, :endutxent_wtmp)
    end

    it 'handles signed negative time_t values in PasswdStruct' do
      pwd = described_class.const_get(:PasswdStruct).new
      pwd[:pw_change] = -1
      pwd[:pw_expire] = -1

      expect(pwd[:pw_change]).to eq(-1)
      expect(pwd[:pw_expire]).to eq(-1)
    end

    it 'round-trips high unsigned 32-bit uid and gid values' do
      nobody = described_class.get_user('nobody', :lastlog => false)
      by_uid = described_class.get_user(nobody.uid, :lastlog => false)
      nogroup = described_class.get_group('nogroup')
      by_gid = described_class.get_group(nogroup.gid)

      expect(by_uid.name).to eq('nobody')
      expect(by_gid.name).to eq('nogroup')
    end
  end
end
