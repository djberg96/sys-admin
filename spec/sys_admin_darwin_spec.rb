# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Sys::Admin, :darwin do
  describe 'Darwin lastlogx parsing' do
    let(:entry) { described_class.const_get(:LastlogxStruct).new }

    before do
      entry[:ll_tv][:tv_sec] = 1_700_000_000
      entry[:ll_tv][:tv_usec] = 123_456
      entry[:ll_line].to_ptr.write_string('ttys001')
      entry[:ll_host].to_ptr.write_string('example.org')
    end

    it 'preserves microsecond login_time and reads line and host' do
      allow(described_class).to receive(:get_lastlog_info).and_return(entry)

      user = described_class.get_user('nobody')
      expect(user.login_time).to eq(Time.at(1_700_000_000, 123_456))
      expect(user.login_device).to eq('ttys001')
      expect(user.login_host).to eq('example.org')
    end

    it 'skips lastlog lookup when lastlog: false is passed to get_user' do
      allow(described_class).to receive(:getlastlogx)

      user = described_class.get_user('nobody', :lastlog => false)
      expect(user.login_time).to be_nil
      expect(described_class).not_to have_received(:getlastlogx)
    end
  end

  describe 'Darwin FFI struct layouts and unsigned IDs' do
    it 'matches macOS 64-bit struct sizes and offsets' do
      tv = described_class.const_get(:Timeval)
      llx = described_class.const_get(:LastlogxStruct)
      pwd = described_class.const_get(:PasswdStruct)
      grp = described_class.const_get(:GroupStruct)

      expect([tv.size, tv.offset_of(:tv_usec)]).to eq([16, 8])
      expect([llx.size, llx.offset_of(:ll_line), llx.offset_of(:ll_host)]).to eq([304, 16, 48])
      expect([pwd.size, pwd.offset_of(:pw_change), pwd.offset_of(:pw_expire)]).to eq([72, 24, 64])
      expect([grp.size, grp.offset_of(:gr_gid), grp.offset_of(:gr_mem)]).to eq([32, 16, 24])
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
