# frozen_string_literal: true

require_relative '../../sys/admin/common'
require 'rbconfig'

# The Linux specific code.

# The Sys module serves as a namespace only.
module Sys
  # The Admin class provides a unified, cross platform replacement for the Etc module.
  class Admin
    # :no-doc:
    BUF_MAX = 65536 # Absolute max buffer size for retry attempts.
    private_constant :BUF_MAX

    # I'm making some aliases here to prevent potential conflicts
    attach_function :open_c, :open, %i[string int], :int
    attach_function :pread_c, :pread, %i[int pointer size_t off_t], :ssize_t
    attach_function :close_c, :close, [:int], :int

    attach_function :getlogin_r, %i[pointer size_t], :int
    attach_function :getpwnam_r, %i[string pointer pointer size_t pointer], :int
    attach_function :getpwuid_r, %i[uid_t pointer pointer size_t pointer], :int
    attach_function :getpwent_r, %i[pointer pointer size_t pointer], :int
    attach_function :getgrent_r, %i[pointer pointer size_t pointer], :int
    attach_function :getgrnam_r, %i[string pointer pointer size_t pointer], :int
    attach_function :getgrgid_r, %i[gid_t pointer pointer size_t pointer], :int

    private_class_method :getlogin_r, :getpwnam_r, :getpwuid_r, :getpwent_r
    private_class_method :getgrent_r, :getgrnam_r, :getgrgid_r
    private_class_method :open_c, :pread_c, :close_c

    # struct passwd from /usr/include/pwd.h
    class PasswdStruct < FFI::Struct
      layout(
        :pw_name, :string,
        :pw_passwd, :string,
        :pw_uid, :uid_t,
        :pw_gid, :gid_t,
        :pw_gecos, :string,
        :pw_dir, :string,
        :pw_shell, :string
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

    # struct lastlog from /usr/include/lastlog.h (bits/utmp.h)
    class LastlogStruct < FFI::Struct
      ll_time_type = RbConfig::CONFIG['host_cpu'] =~ /aarch64|arm64|riscv64|loongarch64/i ? :time_t : :int32

      layout(
        :ll_time, ll_time_type,
        :ll_line, [:char, 32],
        :ll_host, [:char, 256]
      )
    end

    private_constant :LastlogStruct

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
    #--
    # For groups with a large number of members we retry, allocating another
    # 1k on each retry attempt, up to a maximum of 64k, which ought to be way
    # more than you'll ever need.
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
      rescue Errno::ERANGE # Large groups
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

      buf  = FFI::MemoryPointer.new(:char, 1024)
      pbuf = FFI::MemoryPointer.new(:pointer)
      temp = PasswdStruct.new

      begin
        setpwent()

        while getpwent_r(temp, buf, buf.size, pbuf) == 0
          ptr = pbuf.read_pointer

          break if ptr.null?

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

      buf  = FFI::MemoryPointer.new(:char, 1024)
      pbuf = FFI::MemoryPointer.new(:pointer)
      temp = GroupStruct.new

      begin
        setgrent()

        while getgrent_r(temp, buf, buf.size, pbuf) == 0
          ptr = pbuf.read_pointer

          break if ptr.null?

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
        u.gecos        = pwd[:pw_gecos]
        u.dir          = pwd[:pw_dir]
        u.shell        = pwd[:pw_shell]
      end

      log = get_lastlog_info(user.uid)

      if log
        login_device = log[:ll_line].to_s
        login_host   = log[:ll_host].to_s

        user.login_time   = Time.at(log[:ll_time]) if log[:ll_time] > 0
        user.login_device = login_device unless login_device.empty?
        user.login_host   = login_host unless login_host.empty?
      end

      user
    end

    private_class_method :get_user_from_struct

    # NOTE: It seems that Linux, or at least Ubuntu, does not track logins
    # via GDM (Gnome Display Manager) for some reason, so this may not return
    # anything useful.
    #
    # The use of pread was necessary here because it's a sparse file.
    #
    def self.get_lastlog_info(uid)
      logfile = '/var/log/lastlog'
      lastlog = LastlogStruct.new

      begin
        fd = open_c(logfile, File::RDONLY)

        if fd >= 0
          bytes = pread_c(fd, lastlog, lastlog.size, uid * lastlog.size)
          if bytes < 0
            raise Error, "pread function failed: #{strerror(FFI.errno)}"
          end
        else
          lastlog = nil # Ignore, most likely improper permissions
        end
      ensure
        close_c(fd) if fd && fd >= 0
      end

      lastlog
    end

    private_class_method :get_lastlog_info
  end
end
