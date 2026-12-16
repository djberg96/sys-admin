# frozen_string_literal: true

require 'ffi'

# The Sys module serves as a namespace only.
module Sys
  # The Admin class provides a unified, cross platform replacement
  # for the Etc module.
  class Admin
    extend FFI::Library
    ffi_lib FFI::Library::LIBC

    GROUPS_MAX = 65536
    private_constant :GROUPS_MAX

    attach_function :strerror, [:int], :string

    attach_function :getlogin, [], :string
    attach_function :getuid, [], :uid_t
    attach_function :geteuid, [], :uid_t
    attach_function :getpwnam, [:string], :pointer
    attach_function :getpwuid, [:uid_t], :pointer
    attach_function :getpwent, [], :pointer
    attach_function :setpwent, [], :void
    attach_function :endpwent, [], :void

    attach_function :getgrgid, [:gid_t], :pointer
    attach_function :getgrnam, [:string], :pointer
    attach_function :getgrent, [], :pointer
    attach_function :endgrent, [], :void
    attach_function :setgrent, [], :void

    private_class_method :getlogin, :getuid, :geteuid, :getpwnam, :getpwuid
    private_class_method :getpwent, :setpwent, :endpwent, :getgrgid, :getgrnam
    private_class_method :getgrent, :endgrent, :setgrent, :strerror

    begin
      attach_function :getgrouplist, %i[string gid_t pointer pointer], :int
      private_class_method :getgrouplist
    rescue FFI::NotFoundError
      # Platforms without getgrouplist fall back to scanning Sys::Admin.groups.
    end

    # Error typically raised if any of the Sys::Admin methods fail.
    class Error < StandardError; end

    # The User class encapsulates the information found in /etc/passwd.
    class User
      include Comparable

      # Compare users by name. Unnamed users cannot be ordered.
      def <=>(other)
        return nil unless other.is_a?(User) && name && other.name

        name <=> other.name
      end

      # The user name associated with the account.
      attr_accessor :name

      # The user's encrypted password. Deprecated by /etc/shadow.
      attr_accessor :passwd

      # The user's user ID.
      attr_accessor :uid

      # The user's group ID.
      attr_accessor :gid

      # Next date a password change will be needed.
      attr_accessor :change

      # A comment field. Rarely used now.
      attr_accessor :gecos

      # The user's alloted amount of disk space.
      attr_accessor :quota

      # The absolute path name of the user's home directory.
      attr_accessor :dir

      # The user's login shell.
      attr_accessor :shell

      # The account's expiration date
      attr_accessor :expire

      # TODO: Forgot what this is.
      attr_accessor :fields

      # The user's access class.
      attr_accessor :access_class

      # Another comment field.
      attr_accessor :comment

      # Used in the past for password aging. Deprecated by /etc/shadow.
      attr_accessor :age

      # The last time the user logged in.
      attr_accessor :login_time

      # The host name from which the user last logged in.
      attr_accessor :login_host

      # The name of the terminal device the user last logged on with.
      attr_accessor :login_device

      # Creates and returns a User object, which encapsulates the information
      # typically found within an /etc/passwd entry, i.e. a struct passwd.
      #
      # If a block is provided, yields the object back to the block.
      #
      def initialize
        yield self if block_given?
      end

      # An array of group names to which the user belongs, including the
      # user's primary group (and nested groups where supported by the OS).
      #
      # Options:
      # * +system+ (default: true) - When false, excludes system groups whose
      #   names begin with an underscore (e.g. +_appstore+, +_developer+).
      # * +nested+ (default: true) - When false, excludes nested directory
      #   groups and returns only the primary group and direct +gr_mem+ entries.
      # * +supplemental+ (default: true) - When false, returns only the user's
      #   primary group.
      def groups(system: true, nested: true, supplemental: true)
        return [] if name.nil?

        result =
          if !supplemental
            primary_group_list
          elsif nested && gid && Sys::Admin.respond_to?(:getgrouplist, true)
            Sys::Admin.send(:groups_for_user, name, gid)
          else
            direct_groups
          end

        system ? result : result.reject { |group_name| group_name.start_with?('_') }
      end

      private

      def primary_group_list
        return [] unless gid

        [Sys::Admin.get_group(gid).name]
      rescue Error
        []
      end

      def direct_groups
        array = []

        Sys::Admin.groups.each do |grp|
          array << grp.name if grp.members.include?(name) || (gid && grp.gid == gid)
        end

        array.uniq
      end
    end

    # The Group class encapsulates information found in /etc/group.
    class Group
      include Comparable

      # Compare groups by name. Unnamed groups cannot be ordered.
      def <=>(other)
        return nil unless other.is_a?(Group) && name && other.name

        name <=> other.name
      end

      # The name of the group.
      attr_accessor :name

      # The group's group ID.
      attr_accessor :gid

      # An array of members associated with the group.
      attr_accessor :members

      # The group password, if any.
      attr_accessor :passwd

      # Creates and returns a Group object, which encapsulates the information
      # typically found within an /etc/group entry, i.e. a struct group.
      #
      # If a block is provided, yields the object back to the block.
      #
      def initialize
        yield self if block_given?
      end
    end

    # Reads a NULL-terminated C string array (char **) into a Ruby Array.
    # Returns an empty array if the pointer itself is NULL.
    def self.read_array_of_string(ptr)
      return [] if ptr.nil? || ptr.null?

      elements = []
      loc = ptr

      until (element = loc.read_pointer).null?
        elements << element.read_string
        loc += FFI::Type::POINTER.size
      end

      elements
    end

    private_class_method :read_array_of_string

    # Returns the list of group names for +name+ with primary group +gid+
    # using getgrouplist(3), growing the buffer when needed.
    def self.groups_for_user(name, gid)
      size = 64
      ngroups = FFI::MemoryPointer.new(:int)

      loop do
        buf = FFI::MemoryPointer.new(:gid_t, size)
        ngroups.write_int(size)

        rc = getgrouplist(name, gid, buf, ngroups)
        count = ngroups.read_int

        if rc >= 0
          actual = [count, size].min
          gids = actual > 0 ? buf.read_array_of_uint32(actual).uniq : []
          return gids.filter_map do |group_id|
            get_group(group_id).name
          rescue Error
            nil
          end
        end

        next_size = [count, size * 2].max
        raise Error, "getgrouplist function failed for '#{name}'" if next_size > GROUPS_MAX

        size = next_size
      end
    end

    private_class_method :groups_for_user
  end
end
