# frozen_string_literal: true

###############################################################################
# sys_admin_windows_spec.rb
#
# The examples that create local accounts require administrator privileges.
#
# It is assumed that these specs will be run via the 'rake spec' task.
###############################################################################
require 'spec_helper'
require 'securerandom'

RSpec.describe Sys::Admin, :windows do
  let(:host) { Socket.gethostname }

  before do
    @user       = Sys::Admin::User.new
    @user_name  = 'Guest'
    @user_id    = 501        # best guess, may fail
    @group      = Sys::Admin::Group.new
    @group_name = 'Guests'
    @group_id   = 546        # best guess, may fail
  end

  describe 'local account management', :requires_elevated do
    let(:local_user) { "sysadm_u#{SecureRandom.hex(6)}" }
    let(:local_group) { "sysadm_g#{SecureRandom.hex(6)}" }

    def fixture_password
      "Aa1!#{SecureRandom.hex(12)}"
    end

    def with_local_user
      described_class.add_user(:name => local_user, :password => fixture_password)
      begin
        yield
      ensure
        described_class.delete_user(local_user)
      end
    end

    def with_local_group(options = {})
      described_class.add_group(options.merge(:name => local_group))
      begin
        yield
      ensure
        described_class.delete_group(local_group)
      end
    end

    example 'creates, configures and deletes a local user' do
      with_local_user do
        described_class.configure_user(:name => local_user, :description => 'spec user',
                                       :fullname => 'Spec User', :password => fixture_password)
        user = described_class.get_user(local_user, :localaccount => true)
        expect(user.description).to eq('spec user')
        expect(user.full_name).to eq('Spec User')
      end
      expect{ described_class.get_user(local_user, :localaccount => true) }
        .to raise_error(Sys::Admin::Error, /no user found/)
    end

    example 'creates, configures and deletes a local group' do
      with_local_group(:description => 'initial description') do
        expect(described_class.get_group(local_group, :localaccount => true).description).to eq('initial description')
        described_class.configure_group(:name => local_group, :description => 'spec group')
        group = described_class.get_group(local_group, :localaccount => true)
        expect(group.description).to eq('spec group')
      end
      expect{ described_class.get_group(local_group, :localaccount => true) }
        .to raise_error(Sys::Admin::Error, /no group found/)
    end

    example 'adds and removes a local group member' do
      with_local_user do
        with_local_group do
          described_class.add_group_member(local_user, local_group)
          expect(described_class.get_group(local_group, :localaccount => true).members).to include(local_user)
          described_class.remove_group_member(local_user, local_group)
          expect(described_class.get_group(local_group, :localaccount => true).members).not_to include(local_user)
        end
      end
    end
  end

  describe 'lookups for same-named accounts' do
    let(:host) { 'LAPTOP' }
    let(:wmi) { Object.new }
    let(:row_class) do
      Struct.new(:name, :domain, :localaccount, :sid, :sidtype, :caption, :description, :installdate, :status,
                 :accounttype, :disabled, :fullname, :lockout, :passwordchangeable, :passwordexpires,
                 :passwordrequired)
    end

    def stub_adsi_accounts(type, name, local_account, domain_account)
      computer = Object.new
      allow(computer).to receive(:GetObject).with(type, name).and_return(local_account)
      allow(WIN32OLE).to receive(:connect).with("WinNT://#{host},computer").and_return(computer)
      allow(WIN32OLE).to receive(:connect).with("WinNT://CORP/#{name},#{type}").and_return(domain_account)
    end

    before do
      allow(WIN32OLE).to receive(:connect).with("winmgmts:{impersonationLevel=impersonate}!//#{host}/root/cimv2")
                                          .and_return(wmi)
    end

    context 'when looking up users' do
      let(:local_user) { row_class.new('dberger', host, true, 'S-1-5-21-1-2-3-1001') }
      let(:domain_user) { row_class.new('dberger', 'CORP', false, 'S-1-5-21-4-5-6-1001') }

      def adsi_user(gid, group_name, home_dir)
        user = Object.new
        group = Sys::Admin::Group.new { |g| g.name = group_name }
        allow(user).to receive_messages(:PrimaryGroupId => gid, :groups => [group])
        allow(user).to receive(:get).with('HomeDirectory').and_return(home_dir)
        user
      end

      before do
        stub_adsi_accounts('user', 'dberger', adsi_user(513, 'Local Users', ''), adsi_user(514, 'Staff', 'H:\\Staff'))
      end

      it 'gets memberships from the domain of the matched user' do
        allow(wmi).to receive(:execquery).with(/from win32_useraccount/i).and_return([domain_user])
        user = described_class.get_user('dberger', :host => host, :localaccount => false)
        expect([user.sid, user.gid, user.groups]).to eq([domain_user.sid, 514, ['Staff']])
        expect(user.dir).to eq('H:\\Staff')
      end

      it 'uses the same profile on the queried host with or without the local account filter' do
        profile = Struct.new(:sid, :localpath).new(local_user.sid, 'D:\\Profiles\\dberger')
        allow(wmi).to receive(:execquery).with(/from win32_useraccount/i).and_return([local_user])
        allow(wmi).to receive(:execquery).with(/from win32_userprofile where sid = '#{local_user.sid}'/i)
                                         .and_return([profile])
        unfiltered = described_class.get_user('dberger', :host => host)
        filtered = described_class.get_user('dberger', :host => host, :localaccount => true)
        expect([unfiltered.dir, filtered.dir]).to eq([profile.localpath, profile.localpath])
      end

      it 'returns nil when the matched local user has no profile on the queried host' do
        allow(wmi).to receive(:execquery).with(/from win32_useraccount/i).and_return([local_user])
        allow(wmi).to receive(:execquery).with(/from win32_userprofile/i).and_return([])
        expect(described_class.get_user('dberger', :host => host).dir).to be_nil
      end

      it 'resolves each enumerated user independently' do
        profile = Struct.new(:sid, :localpath).new(local_user.sid, 'D:\\Profiles\\dberger')
        allow(wmi).to receive(:execquery).with(/from win32_useraccount/i).and_return([local_user, domain_user])
        allow(wmi).to receive(:execquery).with(/from win32_userprofile\z/i).and_return([profile])
        users = described_class.users(:host => host)
        expect(users.map { |u| [u.sid, u.gid, u.groups] }).to eq(
          [[local_user.sid, 513, ['Local Users']], [domain_user.sid, 514, ['Staff']]]
        )
        expect(users.map(&:dir)).to eq([profile.localpath, 'H:\\Staff'])
      end
    end

    context 'when looking up group members' do
      let(:local_group) { row_class.new('Editors', host, true, 'S-1-5-21-1-2-3-1100') }
      let(:domain_group) { row_class.new('Editors', 'CORP', false, 'S-1-5-21-4-5-6-1100') }

      def adsi_group(member_name)
        Sys::Admin::Group.new { |g| g.members = [Sys::Admin::User.new { |u| u.name = member_name }] }
      end

      before do
        stub_adsi_accounts('group', 'Editors', adsi_group('local-member'), adsi_group('corp-member'))
      end

      it 'gets members from the domain of the matched group' do
        allow(wmi).to receive(:execquery).and_return([domain_group])
        group = described_class.get_group('Editors', :host => host, :localaccount => false)
        expect([group.sid, group.members]).to eq([domain_group.sid, ['corp-member']])
      end

      it 'resolves each enumerated group independently' do
        allow(wmi).to receive(:execquery).and_return([local_group, domain_group])
        groups = described_class.groups(:host => host)
        expect(groups.map { |g| [g.sid, g.members] }).to eq(
          [[local_group.sid, ['local-member']], [domain_group.sid, ['corp-member']]]
        )
      end
    end
  end

  context 'singleton methods' do
    describe 'get_login' do
      example 'get_login basic functionality' do
        expect(described_class).to respond_to(:get_login)
        expect{ described_class.get_login }.not_to raise_error
      end

      example 'get_login returns a string' do
        expect(described_class.get_login).to be_a(String)
        expect(described_class.get_login.size).to be > 0
      end

      example 'get_login decodes UTF-16LE Unicode usernames and passes character count' do
        allow(described_class).to receive(:GetUserNameW) do |buf, nsize|
          expect(nsize.read_ulong).to eq(257)
          utf16 = "Jos\u00E9\0".encode('UTF-16LE').b
          buf.write_bytes(utf16)
          nsize.write_ulong(utf16.bytesize / 2)
          true
        end

        expect(described_class.get_login).to eq("Jos\u00E9")
      end

      example 'get_login accepts optional session keyword argument' do
        expect{ described_class.get_login(:session => true) }.not_to raise_error
      end

      example 'get_login does not accept positional arguments' do
        expect{ described_class.get_login('foo') }.to raise_error(ArgumentError)
      end
    end

    describe 'get_user' do
      example 'get_user basic functionality' do
        expect(described_class).to respond_to(:get_user)
      end

      example 'get_user with string argument works as expected' do
        expect{ described_class.get_user(@user_name, :localaccount => true) }.not_to raise_error
        expect(described_class.get_user(@user_name, :localaccount => true)).to be_a(Sys::Admin::User)
      end

      example 'get user with integer argument works as expected' do
        expect{ described_class.get_user(@user_id, :localaccount => true) }.not_to raise_error
        expect(described_class.get_user(@user_id, :localaccount => true)).to be_a(Sys::Admin::User)
      end

      example 'get_user method by string accepts a hash of options' do
        options = {:host => host, :localaccount => true}
        expect{ described_class.get_user(@user_name, options) }.not_to raise_error
        expect(described_class.get_user(@user_name, options)).to be_a(Sys::Admin::User)
      end

      example 'get_user method by uid accepts a hash of options' do
        options = {:host => host, :localaccount => true}
        expect{ described_class.get_user(@user_id, options) }.not_to raise_error
        expect(described_class.get_user(@user_id, options)).to be_a(Sys::Admin::User)
      end

      example 'get_user method requires an argument' do
        expect{ described_class.get_user }.to raise_error(ArgumentError)
      end
    end

    describe 'users' do
      example 'users method basic functionality' do
        expect(described_class).to respond_to(:users)
        expect{ described_class.users(:localaccount => true) }.not_to raise_error
      end

      example 'users method returns an array of User objects' do
        users = described_class.users(:localaccount => true)
        expect(users).to be_a(Array)
        expect(users).to all(be_a(Sys::Admin::User))
      end

      example 'users sets groups as an array of strings and populates gid' do
        users = described_class.users(:localaccount => true)
        expect(users.first.groups).to all(be_a(String))
        expect(users.first.gid).to be_a(Integer)
      end
    end

    describe 'get_group' do
      example 'get_group basic functionality' do
        expect(described_class).to respond_to(:get_group)
      end

      example 'get_group method returns expected results with a string argument' do
        expect{ described_class.get_group(@group_name, :localaccount => true) }.not_to raise_error
        expect(described_class.get_group(@group_name, :localaccount => true)).to be_a(Sys::Admin::Group)
      end

      example 'get_group method returns expected results with an integer argument' do
        expect{ described_class.get_group(@group_id, :localaccount => true) }.not_to raise_error
        expect(described_class.get_group(@group_id, :localaccount => true)).to be_a(Sys::Admin::Group)
      end

      example 'get_group method accepts a hash of options' do
        options = {:host => host, :localaccount => true}
        expect{ described_class.get_group(@group_name, options) }.not_to raise_error
        expect(described_class.get_group(@group_name, options)).to be_a(Sys::Admin::Group)
      end

      example 'get_group method requires an argument' do
        expect{ described_class.get_group }.to raise_error(ArgumentError)
      end
    end

    describe 'ADSI options handling' do
      example 'add_group sets the description on the group in the requested domain' do
        group_ole = Object.new
        container = Object.new
        allow(group_ole).to receive(:put).with('description', 'Boys')
        allow(group_ole).to receive(:setinfo) do
          expect(group_ole).to have_received(:put).with('description', 'Boys')
        end
        allow(container).to receive(:create).with('group', 'Dudes').and_return(group_ole)
        allow(WIN32OLE).to receive(:connect).with('WinNT://TESTDOM').and_return(container)

        described_class.add_group(:name => 'Dudes', :domain => 'TESTDOM', :description => 'Boys')
        expect(group_ole).to have_received(:setinfo).once
      end

      example 'add_group leaves the group unsaved when ADSI rejects a property' do
        group_ole = Object.new
        container = Object.new
        allow(WIN32OLE).to receive(:connect).with("WinNT://#{host},Computer").and_return(container)
        allow(container).to receive(:create).with('group', 'Editors').and_return(group_ole)
        allow(group_ole).to receive(:put).with('unknown', 'value').and_raise(WIN32OLERuntimeError, 'invalid property')
        allow(group_ole).to receive(:setinfo)

        expect{ described_class.add_group(:name => 'Editors', :unknown => 'value') }
          .to raise_error(Sys::Admin::Error, /invalid property/)
        expect(group_ole).not_to have_received(:setinfo)
      end

      example 'add_user does not pass domain to ADSI put' do
        user_ole = Object.new
        container = Object.new
        allow(user_ole).to receive_messages(:put => nil, :setinfo => nil)
        allow(container).to receive(:create).and_return(user_ole)
        allow(WIN32OLE).to receive(:connect).with('WinNT://TESTDOM').and_return(container)

        described_class.add_user(:name => 'alice', :domain => 'TESTDOM', :fullname => 'Alice')
        expect(user_ole).to have_received(:put).with('fullname', 'Alice')
        expect(user_ole).not_to have_received(:put).with('domain', anything)
      end

      example 'configure_group does not pass domain to ADSI put' do
        group_ole = Object.new
        allow(group_ole).to receive_messages(:put => nil, :setinfo => nil)
        allow(WIN32OLE).to receive(:connect).with('WinNT://TESTDOM/Dudes,group').and_return(group_ole)

        described_class.configure_group(:name => 'Dudes', :domain => 'TESTDOM', :description => 'Boys')
        expect(group_ole).to have_received(:put).with('description', 'Boys')
        expect(group_ole).not_to have_received(:put).with('domain', anything)
      end
    end

    describe 'groups' do
      example 'groups method basic functionality' do
        expect(described_class).to respond_to(:groups)
        expect{ described_class.groups(:localaccount => true) }.not_to raise_error
      end

      example 'groups method returns an array of Group objects' do
        groups = described_class.groups(:localaccount => true)
        expect(groups).to be_a(Array)
        expect(groups).to all(be_a(Sys::Admin::Group))
      end
    end
  end

  context 'User class' do
    example 'caption accessor for User class' do
      expect(@user).to respond_to(:caption)
      expect(@user).to respond_to(:caption=)
    end

    example 'description accessor for User class' do
      expect(@user).to respond_to(:description)
      expect(@user).to respond_to(:description=)
    end

    example 'domain accessor for User class' do
      expect(@user).to respond_to(:domain)
      expect(@user).to respond_to(:domain=)
    end

    example 'password accessor for User class' do
      expect(@user).to respond_to(:password)
      expect(@user).to respond_to(:password=)
    end

    example 'full_name accessor for User class' do
      expect(@user).to respond_to(:full_name)
      expect(@user).to respond_to(:full_name=)
    end

    example 'name accessor for User class' do
      expect(@user).to respond_to(:name)
      expect(@user).to respond_to(:name=)
    end

    example 'sid accessor for User class' do
      expect(@user).to respond_to(:sid)
      expect(@user).to respond_to(:sid=)
    end

    example 'status accessor for User class' do
      expect(@user).to respond_to(:status)
      expect(@user).to respond_to(:status=)
    end

    example 'disabled accessor for User class' do
      expect(@user).to respond_to(:disabled?)
      expect(@user).to respond_to(:disabled=)
    end

    example 'local accessor for User class' do
      expect(@user).to respond_to(:local?)
      expect(@user).to respond_to(:local=)
    end

    example 'lockout accessor for User class' do
      expect(@user).to respond_to(:lockout?)
      expect(@user).to respond_to(:lockout=)
    end

    example 'password_changeable accessor for User class' do
      expect(@user).to respond_to(:password_changeable?)
      expect(@user).to respond_to(:password_changeable=)
    end

    example 'password_expires accessor for User class' do
      expect(@user).to respond_to(:password_expires?)
      expect(@user).to respond_to(:password_expires=)
    end

    example 'password_required accessor for User class' do
      expect(@user).to respond_to(:password_required?)
      expect(@user).to respond_to(:password_required=)
    end

    example 'account_type accessor for User class' do
      expect(@user).to respond_to(:account_type)
      expect(@user).to respond_to(:account_type=)
    end

    example 'uid accessor for User class' do
      expect(@user).to respond_to(:uid)
      expect(@user).to respond_to(:uid=)
    end

    example 'dir accessor for User class' do
      expect(@user).to respond_to(:dir)
      expect(@user).to respond_to(:dir=)
    end

    example 'dir method returns either a string or nil' do
      expect{ @user = described_class.get_user(@user_name, :localaccount => true) }.not_to raise_error
      expect(@user.dir).to be_a(String).or be_a(NilClass)
    end
  end

  context 'Group class' do
    example 'caption accessor for Group class' do
      expect(@group).to respond_to(:caption)
      expect(@group).to respond_to(:caption=)
    end

    example 'description accessor for Group class' do
      expect(@group).to respond_to(:description)
      expect(@group).to respond_to(:description=)
    end

    example 'domain accessor for Group class' do
      expect(@group).to respond_to(:domain)
      expect(@group).to respond_to(:domain=)
    end

    example 'install_date accessor for Group class' do
      expect(@group).to respond_to(:install_date)
      expect(@group).to respond_to(:install_date=)
    end

    example 'name accessor for Group class' do
      expect(@group).to respond_to(:name)
      expect(@group).to respond_to(:name=)
    end

    example 'gid accessor for Group class' do
      expect(@group).to respond_to(:gid)
      expect(@group).to respond_to(:gid=)
    end

    example 'status accessor for Group class' do
      expect(@group).to respond_to(:status)
      expect(@group).to respond_to(:status=)
    end

    example 'sid accessor for Group class' do
      expect(@group).to respond_to(:sid)
      expect(@group).to respond_to(:sid=)
    end

    example 'sid_type accessor for Group class' do
      expect(@group).to respond_to(:sid_type)
      expect(@group).to respond_to(:sid_type=)
    end

    example 'local accessor for Group class' do
      expect(@group).to respond_to(:local?)
      expect(@group).to respond_to(:local=)
    end
  end
end
