# frozen_string_literal: true

require_relative '../../sys/admin/common'
require 'rbconfig'

# The BSD specific code.

# The Sys module serves as a namespace only.
module Sys
  # The Admin class provides a unified, cross platform replacement for the Etc module.
  class Admin
    # :no-doc:
    BUF_MAX = 65536 # Max buffer for retry
    USERPROCESS = 4
    UTXDB_LASTLOGIN = 0

    private_constant :BUF_MAX
    private_constant :USERPROCESS
    private_constant :UTXDB_LASTLOGIN

    attach_function :getlogin_r, %i[pointer size_t], :int
    attach_function :getpwnam_r, %i[string pointer pointer size_t pointer], :int
    attach_function :getpwuid_r, %i[uid_t pointer pointer size_t pointer], :int
    attach_function :getgrnam_r, %i[string pointer pointer size_t pointer], :int
    attach_function :getgrgid_r, %i[gid_t pointer pointer size_t pointer], :int
    attach_function :getutxent, [], :pointer
    attach_function :setutxdb, %i[int pointer], :int
    attach_function :endutxent, [], :void

    private_class_method :getlogin_r, :getpwnam_r, :getpwuid_r, :getgrnam_r, :getgrgid_r
    private_class_method :getutxent, :setutxdb, :endutxent

    class Timeval < FFI::Struct
      layout(:tv_sec, :time_t, :tv_usec, :long)
    end

    class UtmpxStruct < FFI::Struct
      layout(
        :ut_type, :short,
        :ut_tv, Timeval,
        :ut_id, [:char, 8],
        :ut_pid, :pid_t,
        :ut_user, [:char, 32],
        :ut_line, [:char, 16],
        :ut_host, [:char, 128],
        :ut_spare, [:char, 64]
      )
    end

    private_constant :Timeval
    private_constant :UtmpxStruct

    # struct passwd from /usr/include/pwd.h
    class PasswdStruct < FFI::Struct
      fields = %i[
        pw_name string
        pw_passwd string
        pw_uid uid_t
        pw_gid gid_t
        pw_change time_t
        pw_class string
        pw_gecos string
        pw_dir string
        pw_shell string
        pw_expire time_t
      ]

      if RbConfig::CONFIG['host_os'] =~ /freebsd|dragonfly/i
        fields.push(:pw_fields, :int)
      end

      layout(*fields)
    end

    private_constant :PasswdStruct

    # struct group from /usr/include/grp.h
    class GroupStruct < FFI::Struct
      layout(
        :gr_name, :string,
        :gr_passwd, :string,
        :gr_gid, :gid_t,
        :gr_mem, :pointer
      )
    end

    private_constant :GroupStruct

    # Returns the username associated with the process's effective user ID.
    #
    # Pass "session: true" to return the session login name instead.
    # Raises an Error if the session login name cannot be retrieved.
    #--
    # On BSD, the login name is stored as a per-session kernel attribute.
    #
    def self.get_login(session: false)
      if session
        buf = FFI::MemoryPointer.new(:char, 256)
        val = getlogin_r(buf, buf.size)

        if val != 0
          raise Error, "getlogin_r function failed: #{strerror(val)}"
        end

        buf.read_string
      else
        get_user(geteuid()).name
      end
    end

    # Returns a User object for the given name or uid. Raises an error
    # if a user cannot be found.
    #
    # Examples:
    #
    #    Sys::Admin.get_user('joe')
    #    Sys::Admin.get_user(501)
    #
    def self.get_user(uid)
      buf  = FFI::MemoryPointer.new(:char, 1024)
      pbuf = FFI::MemoryPointer.new(:pointer)
      temp = PasswdStruct.new

      if uid.is_a?(String)
        err = getpwnam_r(uid, temp, buf, buf.size, pbuf)
        if err != 0
          raise Error, "getpwnam_r function failed: #{strerror(err)}"
        end
      else
        err = getpwuid_r(uid, temp, buf, buf.size, pbuf)
        if err != 0
          raise Error, "getpwuid_r function failed: #{strerror(err)}"
        end
      end

      ptr = pbuf.read_pointer

      if ptr.null?
        raise Error, "no user found for #{uid}"
      end

      pwd = PasswdStruct.new(ptr)
      get_user_from_struct(pwd)
    end

    # Returns a Group object for the given name or uid. Raises an error
    # if a group cannot be found.
    #
    # Examples:
    #
    #    Sys::Admin.get_group('admin')
    #    Sys::Admin.get_group(101)
    #
    def self.get_group(gid)
      size = 1024
      buf  = FFI::MemoryPointer.new(:char, size)
      pbuf = FFI::MemoryPointer.new(:pointer)
      temp = GroupStruct.new

      begin
        if gid.is_a?(String)
          val = getgrnam_r(gid, temp, buf, buf.size, pbuf)
          fun = 'getgrnam_r'
        else
          val = getgrgid_r(gid, temp, buf, buf.size, pbuf)
          fun = 'getgrgid_r'
        end

        raise SystemCallError.new(fun, val) if val != 0
      rescue Errno::ERANGE
        size += 1024
        raise if size > BUF_MAX
        buf = FFI::MemoryPointer.new(:char, size)
        retry
      end

      ptr = pbuf.read_pointer

      if ptr.null?
        raise Error, "no group found for '#{gid}'"
      end

      grp = GroupStruct.new(ptr)
      get_group_from_struct(grp)
    end

    # Returns an array of User objects for each user on the system.
    #
    # Pass "system: false" to exclude system accounts whose names begin with an
    # underscore.
    #
    def self.users(system: true)
      users = []

      begin
        setpwent()

        until (ptr = getpwent()).null?
          pwd = PasswdStruct.new(ptr)
          next if !system && pwd[:pw_name]&.start_with?('_')

          users << get_user_from_struct(pwd)
        end
      ensure
        endpwent()
      end

      users
    end

    # Returns an array of Group objects for each group on the system.
    #
    # Pass "system: false" to exclude system groups whose names begin with an
    # underscore.
    #
    def self.groups(system: true)
      groups = []

      begin
        setgrent()

        until (ptr = getgrent()).null?
          grp = GroupStruct.new(ptr)
          next if !system && grp[:gr_name]&.start_with?('_')

          groups << get_group_from_struct(grp)
        end
      ensure
        endgrent()
      end

      groups
    end

    # Takes a GroupStruct and converts it to a Group object.
    def self.get_group_from_struct(grp)
      Group.new do |g|
        g.name    = grp[:gr_name]
        g.passwd  = grp[:gr_passwd]
        g.gid     = grp[:gr_gid]
        g.members = read_array_of_string(grp[:gr_mem])
      end
    end

    private_class_method :get_group_from_struct

    # Takes a UserStruct and converts it to a User object.
    def self.get_user_from_struct(pwd)
      user = User.new do |u|
        u.name         = pwd[:pw_name]
        u.passwd       = pwd[:pw_passwd]
        u.uid          = pwd[:pw_uid]
        u.gid          = pwd[:pw_gid]
        u.change       = Time.at(pwd[:pw_change])
        u.access_class = pwd[:pw_class]
        u.gecos        = pwd[:pw_gecos]
        u.dir          = pwd[:pw_dir]
        u.shell        = pwd[:pw_shell]
        u.expire       = Time.at(pwd[:pw_expire])
      end

      log = get_lastlog_info(user.name)

      if log
        user.login_time = log[:time]
        user.login_device = log[:line]
        user.login_host = log[:host]
      end

      user
    end

    private_class_method :get_user_from_struct

    # Get lastlog information for the given user.
    def self.get_lastlog_info(user)
      begin
        return nil if setutxdb(1, nil) != UTXDB_LASTLOGIN

        until (ptr = getutxent).null?
          utmpx = UtmpxStruct.new(ptr)
          next unless utmpx[:ut_type] == USERPROCESS
          next unless utmpx[:ut_user].to_s == user

          return {
            time: Time.at(utmpx[:ut_tv][:tv_sec], utmpx[:ut_tv][:tv_usec]),
            line: utmpx[:ut_line].to_s,
            host: utmpx[:ut_host].to_s
          }
        end

        nil
      ensure
        endutxent
      end
    end

    private_class_method :get_lastlog_info
  end
end
