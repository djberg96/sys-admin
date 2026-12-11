# frozen_string_literal: true

require 'spec_helper'
require 'etc'
require 'rbconfig'

RSpec.describe Sys::Admin, :unix, if: RbConfig::CONFIG['host_os'].match?(/bsd|dragonfly/i) do
  describe 'FreeBSD last-login records', if: RbConfig::CONFIG['host_os'].match?(/freebsd/i) do
    let(:entry) { described_class.const_get(:UtmpxStruct).new }

    before do
      entry[:ut_type] = 4
      entry[:ut_user].to_ptr.write_string('alice')
      entry[:ut_line].to_ptr.write_string('pts/2')
      entry[:ut_host].to_ptr.write_string('example.org')
      entry[:ut_tv][:tv_sec] = 1_700_000_000
      entry[:ut_tv][:tv_usec] = 123_456
      allow(described_class).to receive(:setutxdb).with(1, nil).and_return(0)
      allow(described_class).to receive(:endutxent)
    end

    it 'converts the matching record including microseconds' do
      allow(described_class).to receive(:getutxent).and_return(entry.pointer)

      expect(described_class.send(:get_lastlog_info, 'alice')).to eq(
        time: Time.at(1_700_000_000, 123_456), line: 'pts/2', host: 'example.org'
      )
      expect(described_class).to have_received(:endutxent)
    end

    it 'returns nil when there is no matching user' do
      allow(described_class).to receive(:getutxent).and_return(entry.pointer, FFI::Pointer::NULL)

      expect(described_class.send(:get_lastlog_info, 'bob')).to be_nil
      expect(described_class).to have_received(:endutxent)
    end

    it 'returns nil if the database cannot be opened' do
      allow(described_class).to receive(:setutxdb).and_return(-1)
      expect(described_class).not_to receive(:getutxent)

      expect(described_class.send(:get_lastlog_info, 'alice')).to be_nil
      expect(described_class).to have_received(:endutxent)
    end
  end

  describe '.get_login' do
    it 'returns the effective user name by default' do
      expect(described_class.get_login).to eq(Etc.getpwuid(Process.euid).name)
    end

    it 'returns the session login when requested' do
      allow(described_class).to receive(:getlogin_r) do |buffer, _size|
        buffer.write_string('session-user')
        0
      end

      expect(described_class.get_login(session: true)).to eq('session-user')
    end

    it 'raises an error when the session login cannot be retrieved' do
      allow(described_class).to receive(:getlogin_r).and_return(1)

      expect { described_class.get_login(session: true) }
        .to raise_error(Sys::Admin::Error, /getlogin_r function failed/)
    end
  end
end
