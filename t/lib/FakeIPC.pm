package FakeIPC;
use Mojo::Base -base;
use Mojo::File qw(path curfile tempfile);
use constant THIS_DIR => curfile->dirname;
use lib path(THIS_DIR, '../../lib');

sub send_message {
	my ($self, $args) = @_;
	my $command		= $args->{command}	// '';
	my $hash		= $args->{hash}		// '';

	my @git_log = ({
		body	=> 'A  blog/2999-06-08.md',
		date	=> '2999-06-08 11:03 +0000',
		hash	=> 'df78309',
		subject => 'Full snapshot on Bliptown'
    },
    {
		body	=> 'A  blog/2999-05-30.md',
		date	=> '2999-05-30 10:12 +0000',
		hash	=> '5fc620b',
		subject => 'Full snapshot on Bliptown'
    },
    {
		body	=> 'A  blog/2999-05-29.md',
		date	=> '2999-05-29 21:12 +0000',
		hash	=> 'aa569c5',
		subject => 'Full snapshot on Bliptown'
    });

	my $system_user		= $args->{system_user}	// '';
	my $username		= $args->{username}		// '';
	my $email			= $args->{email}		// '';
	my $filenames		= $args->{filenames}	// [ qw(foo bar baz) ];
	my $filename		= $args->{filename}		// 'foo';
	my $domain			= $args->{domain}		// '';

	my $rename_res = '';
	if ($command eq 'rename_files') {
		$rename_res = "Renamed files: " . join '; ', map { "$_->{old} -> $_->{new}" } @{$filenames};
	}

	my $delete_res = '';
	if ($command eq 'delete_files') {
		$delete_res = "Deleted files: " . join '; ', @{$filenames};
	}

	my %responses = (
		'write_blob'		=> "Wrote file: $filename",
		'update_file'		=> "Updated file: $filename",
		'rename_files'		=> $rename_res,
		'delete_files'		=> $delete_res,
		'make_directory'	=> "Created directory: $filename",
		'user_delete'		=> "Deleted user: $username",
	);

	my @git_hash_commands = qw(git_log_file git_show_diff git_checkout_file);

	if (grep { $command eq $_ } @git_hash_commands) {
		unless (grep { $hash eq $_ } map { $_->{hash} } @git_log) {
			return { info => '', error => "Invalid hash: $hash" }
		}
	}
	
	my $res = $responses{$command};
	if ($res) {
		return { info => $res, error => '' };
	}
	else {
		return { info => '', error => "Command not permitted: $command" };
	}
}

return 1;
