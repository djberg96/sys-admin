# frozen_string_literal: true

require 'rbconfig'
require 'rspec'
require 'sys-admin'
require 'sys_admin_shared'

RSpec.configure do |config|
  config.include_context(Sys::Admin)
  config.filter_run_excluding(:darwin) unless RbConfig::CONFIG['host_os'].match?(/darwin|mach/i)
  config.filter_run_excluding(:linux) unless RbConfig::CONFIG['host_os'].match?(/linux/i)
  config.filter_run_excluding(:windows) unless Gem.win_platform?

  if Gem.win_platform?
    require 'win32-security'
    require 'socket'

    config.filter_run_excluding(:unix)

    config.before(:each, :requires_elevated) do
      skip 'skipped unless administrator privileges' unless Win32::Security.elevated_security?
    end
  end
end
