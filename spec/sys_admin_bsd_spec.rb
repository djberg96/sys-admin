# frozen_string_literal: true

require 'spec_helper'
require 'etc'
require 'rbconfig'

RSpec.describe Sys::Admin, :unix, if: RbConfig::CONFIG['host_os'].match?(/bsd|dragonfly/i) do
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
