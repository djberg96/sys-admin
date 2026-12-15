# frozen_string_literal: true

require 'spec_helper'
require 'rbconfig'

RSpec.describe Sys::Admin, :linux do
  describe 'Linux FFI functions' do
    it 'attaches getlogin_r and keeps FFI helpers private' do
      public_methods = described_class.methods(false)

      expect(described_class.respond_to?(:getlogin_r, true)).to be(true)
      expect(public_methods).not_to include(:getlogin_r, :getpwnam_r, :getpwuid_r, :getpwent_r)
      expect(public_methods).not_to include(:getgrent_r, :getgrnam_r, :open_c, :pread_c, :close_c)
    end
  end

  describe 'Linux error handling' do
    it 'uses the return value from getlogin_r for error messages' do
      allow(described_class).to receive(:getlogin_r).and_return(Errno::ERANGE::Errno)
      expected = described_class.send(:strerror, Errno::ERANGE::Errno)

      expect { described_class.get_login(:session => true) }
        .to raise_error(Sys::Admin::Error, /#{Regexp.escape(expected)}/)
    end

    it 'uses the return value from getpwnam_r for error messages' do
      allow(described_class).to receive(:getpwnam_r).and_return(Errno::ERANGE::Errno)
      expected = described_class.send(:strerror, Errno::ERANGE::Errno)

      expect { described_class.get_user('nobody') }
        .to raise_error(Sys::Admin::Error, /getpwnam_r function failed: #{Regexp.escape(expected)}/)
    end

    it 'raises an error when pread_c returns a negative value' do
      allow(described_class).to receive_messages(:open_c => 3, :pread_c => -1, :close_c => 0)

      expect { described_class.send(:get_lastlog_info, 0) }
        .to raise_error(Sys::Admin::Error, /pread function failed/)
    end
  end

  describe 'Linux FFI struct layouts' do
    it 'matches 64-bit Linux struct sizes and offsets', :if => FFI::Platform::ADDRESS_SIZE == 64 do
      pwd = described_class.const_get(:PasswdStruct)
      grp = described_class.const_get(:GroupStruct)
      ll  = described_class.const_get(:LastlogStruct)
      ll_time_size = RbConfig::CONFIG['host_cpu'].match?(/aarch64|arm64|riscv64|loongarch64/i) ? 8 : 4

      expect([pwd.size, pwd.offset_of(:pw_uid), pwd.offset_of(:pw_gid)]).to eq([48, 16, 20])
      expect([grp.size, grp.offset_of(:gr_gid), grp.offset_of(:gr_mem)]).to eq([32, 16, 24])
      expect([ll.size, ll.offset_of(:ll_line), ll.offset_of(:ll_host)])
        .to eq([ll_time_size + 288, ll_time_size, ll_time_size + 32])
    end

    it 'parses lastlog records onto User objects' do
      entry = described_class.const_get(:LastlogStruct).new
      entry[:ll_time] = 1_700_000_000
      entry[:ll_line].to_ptr.write_string('pts/0')
      entry[:ll_host].to_ptr.write_string('example.org')
      allow(described_class).to receive(:get_lastlog_info).and_return(entry)

      user = described_class.get_user('nobody')
      expect(user.login_time).to eq(Time.at(1_700_000_000))
      expect(user.login_device).to eq('pts/0')
      expect(user.login_host).to eq('example.org')
    end
  end
end
