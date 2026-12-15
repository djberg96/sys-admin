# frozen_string_literal: true

###############################################################################
# sys_admin_unix_rspec.rb
#
# Test suite for the Unix version of sys-admin. This test should be run
# via the 'rake spec' task.
###############################################################################
require 'spec_helper'

RSpec.describe Sys::Admin, :unix do
  let(:user)     { 'nobody' }
  let(:user_id)  { 0 }
  let(:group)    { 'sys' }
  let(:group_id) { 3 }

  context 'singleton methods' do
    describe 'get_login' do
      example 'get_login basic functionality' do
        expect(described_class).to respond_to(:get_login)
        expect{ described_class.get_login }.not_to raise_error
      end

      example 'get_login returns a string' do
        expect(described_class.get_login).to be_a(String)
        expect(described_class.get_login.length).to be > 0
      end

      example 'returns the effective user name by default' do
        expect(described_class.get_login).to eq(Etc.getpwuid(Process.euid).name)
      end

      example 'returns the session login when requested' do
        allow(described_class).to receive(:getlogin_r) do |buffer, _size|
          buffer.write_string('session-user')
          0
        end

        expect(described_class.get_login(session: true)).to eq('session-user')
      end

      example 'raises an error when the session login cannot be retrieved' do
        FFI.errno = 0
        allow(described_class).to receive(:getlogin_r).and_return(Errno::ERANGE::Errno)
        expected = described_class.send(:strerror, Errno::ERANGE::Errno)

        expect { described_class.get_login(:session => true) }
          .to raise_error(Sys::Admin::Error, /getlogin_r function failed: #{Regexp.escape(expected)}/)
      end
    end

    describe 'get_user' do
      example 'get_user basic functionality' do
        expect(described_class).to respond_to(:get_user)
        expect{ described_class.get_user(user) }.not_to raise_error
        expect{ described_class.get_user(user_id) }.not_to raise_error
      end

      example 'get_user with a string argument works as expected' do
        expect(described_class.get_user(user)).to be_a(Sys::Admin::User)
      end

      example 'get_user with an integer argument works as expected' do
        expect(described_class.get_user(user_id)).to be_a(Sys::Admin::User)
      end

      example 'get_user requires at least one argument' do
        expect{ described_class.get_user }.to raise_error(ArgumentError)
      end

      example 'get_user requires a string or integer argument' do
        expect{ described_class.get_user([]) }.to raise_error(TypeError)
      end

      example 'get_user raises an Error if the user cannot be found' do
        expect{ described_class.get_user('foofoofoo') }.to raise_error(Sys::Admin::Error)
      end

      example 'get_user uses the getpwnam_r return code for error messages' do
        FFI.errno = 0
        allow(described_class).to receive(:getpwnam_r).and_return(Errno::ERANGE::Errno)
        expected = described_class.send(:strerror, Errno::ERANGE::Errno)

        expect { described_class.get_user(user) }
          .to raise_error(Sys::Admin::Error, /getpwnam_r function failed: #{Regexp.escape(expected)}/)
      end

      example 'get_user uses the getpwuid_r return code for error messages' do
        FFI.errno = 0
        allow(described_class).to receive(:getpwuid_r).and_return(Errno::ERANGE::Errno)
        expected = described_class.send(:strerror, Errno::ERANGE::Errno)

        expect { described_class.get_user(user_id) }
          .to raise_error(Sys::Admin::Error, /getpwuid_r function failed: #{Regexp.escape(expected)}/)
      end
    end

    describe 'users' do
      example 'users basic functionality' do
        expect(described_class).to respond_to(:users)
        expect{ described_class.users }.not_to raise_error
      end

      example 'users returns an array of User objects' do
        users = described_class.users
        expect(users).to be_a(Array)
        expect(users).to all(be_a(Sys::Admin::User))
      end

      example 'users accepts an optional lastlog argument on darwin', :darwin do
        users = described_class.users(:lastlog => false)
        expect(users).to be_a(Array)
        expect(users).to all(be_a(Sys::Admin::User))
        expect(users.first.login_time).to be_nil
      end

      example 'users with system: false excludes underscore-prefixed accounts' do
        users = described_class.users(:system => false)
        expect(users).to be_a(Array)
        expect(users).to all(be_a(Sys::Admin::User))
        expect(users.map(&:name)).not_to include(a_string_starting_with('_'))
      end
    end

    describe 'get_group' do
      before do
        described_class.class_eval do
          public :getgrgid_r
        end
      end

      example 'get_group basic functionality' do
        expect(described_class).to respond_to(:get_group)
        expect{ described_class.get_group(group) }.not_to raise_error
        expect{ described_class.get_group(group_id) }.not_to raise_error
      end

      example 'get_group accepts a string argument' do
        expect(described_class.get_group(group)).to be_a(Sys::Admin::Group)
      end

      example 'get_group accepts an integer argument' do
        expect(described_class.get_group(group_id)).to be_a(Sys::Admin::Group)
      end

      example 'get_group requires one argument only' do
        expect{ described_class.get_group }.to raise_error(ArgumentError)
        expect{ described_class.get_group(group_id, group_id) }.to raise_error(ArgumentError)
      end

      example 'get_group raises a TypeError if an invalid type is passed' do
        expect{ described_class.get_group([]) }.to raise_error(TypeError)
      end

      example 'get_group raises an Error if the group cannot be found' do
        expect{ described_class.get_group(123456789) }.to raise_error(Sys::Admin::Error)
        expect{ described_class.get_group('foofoofoo') }.to raise_error(Sys::Admin::Error)
      end

      example 'get_group handles large groups and will retry an ERANGE' do
        allow(described_class).to receive(:getgrgid_r).with(any_args).and_return(34)
        allow(described_class).to receive(:getgrgid_r).with(any_args).and_call_original
        expect{ described_class.get_group(group_id) }.not_to raise_error
      end

      example 'get_group raises ENOENT for an ENOENT from getgrgid_r' do
        allow(described_class).to receive(:getgrgid_r).and_return(Errno::ENOENT::Errno)
        expect { described_class.get_group(group_id) }.to raise_error(Errno::ENOENT)
      end

      example 'get_group will raise the expected error for a failed getgrxxx function call' do
        allow(described_class).to receive(:getgrgid_r).with(any_args).and_return(22)
        allow_any_instance_of(FFI::MemoryPointer).to receive(:null?).and_return(true)
        expect{ described_class.get_group(group_id) }.to raise_error(Errno::EINVAL)
      end

      example 'get_group will not retry failures other than an ERANGE' do
        expect(described_class).to receive(:getgrgid_r).once.and_return(Errno::EAGAIN::Errno)
        expect{ described_class.get_group(group_id) }.to raise_error(Errno::EAGAIN)
      end
    end

    describe 'groups' do
      example 'groups basic functionality' do
        expect(described_class).to respond_to(:groups)
        expect{ described_class.groups }.not_to raise_error
      end

      example 'groups returns an array of Group objects' do
        groups = described_class.groups
        expect(groups).to be_a(Array)
        expect(groups).to all(be_a(Sys::Admin::Group))
      end

      example 'groups with system: false excludes underscore-prefixed groups' do
        groups = described_class.groups(:system => false)
        expect(groups).to be_a(Array)
        expect(groups).to all(be_a(Sys::Admin::Group))
        expect(groups.map(&:name)).not_to include(a_string_starting_with('_'))
      end

      example 'groups method does not accept positional arguments' do
        expect{ described_class.groups(group_id) }.to raise_error(ArgumentError)
      end
    end
  end

  context 'instance methods' do
    describe 'User instance methods' do
      example 'user.name behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:name)
        expect(user.name).to be_a(String)
      end

      example 'user.passwd behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:passwd)
        expect(user.passwd).to be_a(String)
      end

      example 'user.uid behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:uid)
        expect(user.uid).to be_a(Integer)
      end

      example 'user.gid behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:gid)
        expect(user.gid).to be_a(Integer)
      end

      example 'user.dir behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:dir)
        expect(user.dir).to be_a(String)
      end

      example 'user.shell behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:shell)
        expect(user.shell).to be_a(String)
      end

      example 'user.gecos behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:gecos)
        expect(user.gecos).to be_a(String).or be_nil
      end

      example 'user.quota behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:quota)
        expect(user.quota).to be_a(Integer).or be_nil
      end

      example 'user.age behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:age)
        expect(user.age).to be_a(Integer).or be_nil
      end

      example 'user.access behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:access_class)
        expect(user.access_class).to be_a(String).or be_nil
      end

      example 'user.comment behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:comment)
        expect(user.comment).to be_a(String).or be_nil
      end

      example 'user.expire behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:expire)
        expect(user.expire).to be_a(Time).or be_nil
      end

      example 'user.change behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:change)
        expect(user.change).to be_a(Time).or be_nil
      end

      example 'user.login_time behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:login_time)
        expect(user.login_time).to be_a(Time).or be_nil
      end

      example 'user.login_device behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:login_device)
        expect(user.login_device).to be_a(String).or be_nil
      end

      example 'user.login_host behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:login_host)
        expect(user.login_host).to be_a(String).or be_nil
      end

      example 'user.groups behaves as expected' do
        user = described_class.get_user(user_id)
        expect(user).to respond_to(:groups)
        expect(user.groups).to be_a(Array)
      end

      example 'user.groups includes the primary group without scanning all groups' do
        current_user = described_class.get_user(Process.euid)
        primary_group = described_class.get_group(current_user.gid).name
        allow(described_class).to receive(:groups)

        expect(current_user.groups).to include(primary_group)
        expect(described_class).not_to have_received(:groups)
      end

      example 'user.groups retries with a larger buffer when getgrouplist returns -1' do
        calls = 0
        allow(described_class).to receive(:getgrouplist) do |_name, _gid, buf, ngroups|
          calls += 1
          next -1 if calls == 1

          buf.write_array_of_uint32([group_id, group_id, 999_999_999])
          ngroups.write_int(3)
          0
        end

        expect(described_class.get_user(user).groups).to eq([described_class.get_group(group_id).name])
        expect(calls).to eq(2)
      end

      example 'user.groups returns an empty array when name is nil' do
        expect(Sys::Admin::User.new.groups).to eq([])
      end

      example 'user.groups with system: false excludes underscore-prefixed groups' do
        current_user = described_class.get_user(Process.euid)
        allow(described_class).to receive(:groups_for_user).and_return(%w[staff _developer admin _appstore])

        expect(current_user.groups(:system => false)).to eq(%w[staff admin])
      end

      example 'user.groups with nested: false returns only direct memberships and primary group' do
        current_user = described_class.get_user(Process.euid)
        g1 = instance_double(Sys::Admin::Group, :name => 'staff', :gid => current_user.gid, :members => [])
        g2 = instance_double(Sys::Admin::Group, :name => '_dev', :gid => 999, :members => [current_user.name])
        allow(described_class).to receive_messages(:groups => [g1, g1, g2], :getgrouplist => 0)

        expect(current_user.groups(:nested => false)).to eq(%w[staff _dev])
        expect(current_user.groups(:nested => false, :system => false)).to eq(%w[staff])
        expect(described_class).not_to have_received(:getgrouplist)
      end

      example 'user.groups with supplemental: false returns only the primary group' do
        current_user = described_class.get_user(Process.euid)
        primary_group = described_class.get_group(current_user.gid).name
        allow(described_class).to receive(:getgrouplist)
        allow(described_class).to receive(:groups)

        expect(current_user.groups(:supplemental => false)).to eq([primary_group])
        expect(described_class).not_to have_received(:getgrouplist)
        expect(described_class).not_to have_received(:groups)
      end
    end

    describe 'Group instance methods' do
      example 'group.name behaves as expected' do
        group = described_class.get_group(group_id)
        expect(group).to respond_to(:name)
        expect(group.name).to be_a(String)
      end

      example 'group.gid behaves as expected' do
        group = described_class.get_group(group_id)
        expect(group).to respond_to(:gid)
        expect(group.gid).to be_a(Integer)
      end

      example 'group.members behaves as expected' do
        group = described_class.get_group(group_id)
        expect(group).to respond_to(:members)
        expect(group.members).to be_a(Array)
      end

      example 'group.passwd behaves as expected' do
        group = described_class.get_group(group_id)
        expect(group).to respond_to(:passwd)
        expect(group.passwd).to be_a(String)
      end
    end
  end

  context 'ffi functions' do
    example 'ffi functions are private' do
      methods = described_class.methods(false).map(&:to_s)
      expect(methods).not_to include(
        'getlogin', 'getlogin_r', 'strerror', 'read_array_of_string', 'getgrouplist', 'groups_for_user'
      )
    end

    example 'does not monkey-patch FFI::Pointer' do
      loc = if FFI::Pointer.method_defined?(:read_array_of_string)
              FFI::Pointer.instance_method(:read_array_of_string).source_location
            end

      expect(loc&.first.to_s).not_to include('sys/admin')
    end

    example 'read_array_of_string returns an empty array for NULL or nil pointers' do
      expect(described_class.send(:read_array_of_string, FFI::Pointer::NULL)).to eq([])
      expect(described_class.send(:read_array_of_string, nil)).to eq([])
    end

    example 'read_array_of_string reads a NULL-terminated array of C strings' do
      strings = %w[alice bob].map { |s| FFI::MemoryPointer.from_string(s) }
      array_ptr = FFI::MemoryPointer.new(:pointer, strings.length + 1)
      array_ptr.write_array_of_pointer(strings + [FFI::Pointer::NULL])

      expect(described_class.send(:read_array_of_string, array_ptr)).to eq(%w[alice bob])
    end
  end
end
