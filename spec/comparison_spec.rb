# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Sys::Admin do
  [Sys::Admin::User, Sys::Admin::Group].each do |account_class|
    context account_class.to_s do
      def account(klass, name)
        klass.new { |object| object.name = name }
      end

      example 'compares and sorts by name' do
        alice = account(account_class, 'alice')
        bob = account(account_class, 'bob')

        expect(alice).to be < bob
        expect(bob).to be > alice
        expect([bob, alice].sort).to eq([alice, bob])
        expect(alice).to eq(account(account_class, 'alice'))
      end

      example 'does not compare to another type or an unnamed object' do
        named = account(account_class, 'alice')
        unnamed = account(account_class, nil)
        other_class = account_class == Sys::Admin::User ? Sys::Admin::Group : Sys::Admin::User

        expect(named <=> account(other_class, 'alice')).to be_nil
        expect(named <=> 'alice').to be_nil
        expect(named <=> unnamed).to be_nil
        expect(unnamed <=> named).to be_nil
        expect { named < unnamed }.to raise_error(ArgumentError)
      end
    end
  end
end
