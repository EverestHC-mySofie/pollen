# frozen_string_literal: true

require_relative 'lib/pollen/version'

Gem::Specification.new do |spec|
  spec.name        = 'pollen'
  spec.version     = Pollen::VERSION
  spec.authors     = ['Jef Mathiot']
  spec.email       = ['jeff.mathiot@gmail.com']
  spec.homepage    = 'https://github.com/everestHC-mySofie/pollen'
  spec.summary     = 'An HTTP Pub/Sub engine for Rails.'
  spec.description = 'An HTTP Pub/Sub engine for Rails.'
  spec.license     = 'MIT'

  spec.required_ruby_version = '>= 3.1.0'

  spec.metadata['homepage_uri'] = spec.homepage
  spec.metadata['source_code_uri'] = 'https://github.com/everestHC-mySofie/pollen'

  spec.files = Dir.chdir(File.expand_path(__dir__)) do
    Dir['{app,config,db,lib}/**/*', 'MIT-LICENSE', 'Rakefile', 'README.md']
  end

  # Only the frameworks Pollen uses (an engine, a model, a middleware), not the `rails` gem: it would
  # install Action Cable, Action Mailbox and Action Text in every application using Pollen.
  spec.add_dependency 'actionpack', '>= 7.2.0'
  spec.add_dependency 'activerecord', '>= 7.2.0'
  spec.add_dependency 'activesupport', '>= 7.2.0'
  spec.add_dependency 'railties', '>= 7.2.0'
  spec.add_dependency 'redis'
  spec.metadata['rubygems_mfa_required'] = 'true'
end
