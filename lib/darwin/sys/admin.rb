# frozen_string_literal: true

require_relative '../../sys/admin/common'

# The Darwin specific code.

# The Sys module serves as a namespace only.
module Sys
  # The Admin class provides a unified, cross platform replacement for the Etc module.
  class Admin
    # :no-doc:
    BUF_MAX = 65536 # Max buf size for retry.
    USER_PROCESS = 7 # USER_PROCESS from /usr/include/utmpx.h

    private_constant :BUF_MAX
    private_constant :USER_PROCESS

    attach_function :getlogin_r, %i[pointer size_t], :int
    attach_function :getpwnam_r, %i[string pointer pointer size_t pointer], :int
    attach_function :getpwuid_r, %i[uid_t pointer pointer size_t pointer], :int
    attach_function :getgrnam_r, %i[string pointer pointer size_t pointer], :int
    attach_function :getgrgid_r, %i[gid_t pointer pointer size_t pointer], :int
    attach_function :getlastlogxbyname, %i[string pointer], :pointer
    attach_function :setutxent_wtmp, [:int], :void
    attach_function :getutxent_wtmp, [], :pointer
    attach_function :endutxent_wtmp, [], :void

    private_class_method :getlogin_r, :getpwnam_r, :getpwuid_r
    private_class_method :getgrnam_r, :getgrgid_r, :getlastlogxbyname
    private_class_method :setutxent_wtmp, :getutxent_wtmp, :endutxent_wtmp

    # struct passwd from /usr/include/pwd.h
    class PasswdStruct < FFI::Struct
      layout(
        :pw_name, :string,
        :pw_passwd, :string,
        :pw_uid, :uid_t,
        :pw_gid, :gid_t,
        :pw_change, :time_t,
        :pw_class, :string,
        :pw_gecos, :string,
        :pw_dir, :string,
        :pw_shell, :string,
        :pw_expire, :time_t
      )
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

    # struct timeval from /usr/include/sys/_types/_timeval.h
    class Timeval < FFI::Struct
      layout(
        :tv_sec, :time_t,
        :tv_usec, :int32 # __darwin_suseconds_t is int32_t on both x86_64 and arm64
      )
    end

    private_constant :Timeval

    # struct lastlogx from /usr/include/utmpx.h
    class LastlogxStruct < FFI::Struct
      layout(
        :ll_tv, Timeval,
        :ll_line, [:char, 32],
        :ll_host, [:char, 256]
      )
    end

    private_constant :LastlogxStruct

    # struct utmpx from /usr/include/utmpx.h
    class UtmpxStruct < FFI::Struct
      layout(
        :ut_user, [:char, 256],
        :ut_id, [:char, 4],
        :ut_line, [:char, 32],
        :ut_pid, :pid_t,
        :ut_type, :short,
        :ut_tv, Timeval,
        :ut_host, [:char, 256],
        :ut_pad, [:uint32, 16]
      )
    end

    private_constant :UtmpxStruct

    # Returns the login for the current process.
    #
    # Pass "session: true" to return the session login name instead.
    # Raises an Error if the session login name cannot be retrieved.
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
        get_user(geteuid(), :lastlog => false).name
      end
    end

    # Returns a User object for the given name or uid. Raises an error
    # if a user cannot be found.
    #
    # Examples:
    #
    #    Sys::Admin.get_user('joe')
    #    Sys::Admin.get_user(501)
    #    Sys::Admin.get_user('joe', :lastlog => false) # Less info but faster
    #
    # Set the :lastlog option to false if you want to ignore lastlog
    # information and speed this method up considerably.
    #
    def self.get_user(uid, options = {})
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
      get_user_from_struct(pwd, options)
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
    # Examples:
    #
    #   Sys::Admin.users
    #   Sys::Admin.users(:lastlog => false) # Skip lastlog collection
    #   Sys::Admin.users(:system => false)  # Exclude underscore-prefixed system accounts
    #
    # Set :lastlog to false to skip collecting lastlog information, and :system
    # to false to exclude system accounts whose names begin with an underscore.
    #
    def self.users(options = {})
      users = []
      include_system = options.fetch(:system, true)
      lastlog_map = options[:lastlog] == false ? nil : get_all_lastlog_info

      begin
        setpwent()

        until (ptr = getpwent()).null?
          pwd = PasswdStruct.new(ptr)
          next if !include_system && pwd[:pw_name]&.start_with?('_')

          users << get_user_from_struct(pwd, options, lastlog_map)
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
    def self.get_user_from_struct(pwd, options, lastlog_map = nil)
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

      unless options[:lastlog] == false
        log = lastlog_map ? lastlog_map[user.name] : get_lastlog_info(user.name)

        if log
          user.login_time = log[:time]
          user.login_device = log[:line]
          user.login_host = log[:host]
        end
      end

      user
    end

    private_class_method :get_user_from_struct

    # Gets lastlog information for the given user name.
    def self.get_lastlog_info(name)
      lastlog = LastlogxStruct.new

      # We don't check for failure here because most will fail due to
      # lack of permissions and/or simple lack of information.
      ptr = getlastlogxbyname(name, lastlog)
      return nil if ptr.null?

      line = lastlog[:ll_line].to_s
      host = lastlog[:ll_host].to_s

      {
        :time => Time.at(lastlog[:ll_tv][:tv_sec], lastlog[:ll_tv][:tv_usec]),
        :line => line.empty? ? nil : line,
        :host => host.empty? ? nil : host
      }
    end

    private_class_method :get_lastlog_info

    # Collects the latest login record per user in a single wtmp pass.
    def self.get_all_lastlog_info
      records = {}

      begin
        setutxent_wtmp(0)

        until (ptr = getutxent_wtmp()).null?
          utmpx = UtmpxStruct.new(ptr)
          next unless utmpx[:ut_type] == USER_PROCESS

          user = utmpx[:ut_user].to_s
          next if user.empty?

          time = Time.at(utmpx[:ut_tv][:tv_sec], utmpx[:ut_tv][:tv_usec])
          existing = records[user]
          next if existing && existing[:time] >= time

          line = utmpx[:ut_line].to_s
          host = utmpx[:ut_host].to_s

          records[user] = {
            :time => time,
            :line => line.empty? ? nil : line,
            :host => host.empty? ? nil : host
          }
        end
      ensure
        endutxent_wtmp()
      end

      records
    end

    private_class_method :get_all_lastlog_info
  end
end
