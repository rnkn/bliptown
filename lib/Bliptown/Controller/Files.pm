package Bliptown::Controller::Files;
use Mojo::Base 'Mojolicious::Controller';
use Mojo::File qw(path);
use Mojo::Util qw(encode decode);
use POSIX qw(strftime);
use Text::Glob qw(glob_to_regex_string);

sub new_file {
	my $c = shift;
	my $username = $c->session('username');
	my $filename = $c->param('name');
	my $ext = $c->param('ext');
	my $dir = $c->param('dir');
	my $basename = path($filename)->basename;
	my $dir_path = path($dir, $filename)->dirname // '';
	my $redirect = $c->param('back_to') // $c->url_for('list_files');

	my $user_path = path($ENV{BLIPTOWN_DATA_HOME}, 'users', $username)->to_abs;
	$dir_path = path($user_path, $dir_path);

	unless (-d $dir_path) {
		my $res = $c->ipc->send_message({
			command => 'make_directory',
			system_user => $username,
			filenames => $dir_path->to_string,
		});
		return $c->reply->exception($res->{error}) if $res->{error};
		$c->log->debug($res->{info});
	}

	my $path = path($dir_path, "$basename.$ext");
	my $content = '';
	if ($ext eq 'md') {
		my $template = $c->util->get_template($dir_path);
		$content = $template if $template;
	}

	my $email = $c->get_user_rec->{email};

	my $res = $c->ipc->send_message({
		command => 'update_file',
		system_user => $username,
		email => $email,
		filename => $path->to_string,
		content => $content,
	});
	return $c->reply->exception($res->{error}) if $res->{error};
	$c->log->debug($res->{info});

	return $c->redirect_to($redirect);
}

sub list_files {
	my $c = shift;
	my $search = $c->param('search');
	my $sort = $c->param('sort') // 'name';
	my $dir = $c->param('catchall') // '';
	my $user_path = $c->get_cur_user_path;
	my $dir_path = $dir ? path($user_path, $dir) : $user_path;
	my $dir_path_utf8 = $dir ? path($user_path, encode('UTF-8', $dir)) : $user_path;
	return $c->reply->not_found unless -d $dir_path;

	my $search_re = glob_to_regex_string($search) if $search;

	my @files;
	my $max_depth = $search_re ? undef : 1;
	my @tree = $dir_path_utf8->list_tree({ dir => 1, max_depth => $max_depth })->each;
	foreach my $path_utf8 (@tree) {
		my $path = path(decode('UTF-8', $path_utf8));
		my $is_dir = -d $path;
		my $path_rel_user_path = $path->to_rel($user_path);
		my $path_rel_dir_path = $path->to_rel($dir_path);
		my $link_target = eval { readlink $path };
		my $stats = $link_target ? $path->lstat : $path->stat;
		my $url = Mojo::URL->new('/');
		$link_target ? $url->path(join '/', ($dir, $link_target)) : $url->path($path_rel_user_path->to_string);

		map { $url =~ s/\.$_$// } @{$c->app->config->{render_exts}};
		$url =~ s/index$//;

		push @files, {
			abs_filename => $path_rel_user_path->to_string,
			rel_filename => $path_rel_dir_path->to_string,
			link_target => $link_target,
			is_dir => $is_dir,
			url => $url,
			size => $stats->size,
			mtime => $stats->mtime,
		}
	};

	@files = grep { $_->{rel_filename} =~ $search_re } @files if $search_re;

	my %sorting = (
		name => 'rel_filename',
		size => 'size',
		date => 'mtime'
	);

	my $key = $sorting{$sort};
	if ($key eq 'mtime') {
		@files = sort { $b->{$key} cmp $a->{$key} } @files;
	} elsif ($key eq 'size') {
		@files = sort { $b->{$key} <=> $a->{$key} } @files;
	} else {
		@files = sort { $a->{$key} cmp $b->{$key} } @files;
	}

	foreach my $file (@files) {
		$file->{size} = $c->util->format_human_size($file->{size});
		$file->{mtime} = strftime('%Y-%m-%d %H:%M %z', localtime($file->{mtime}));
	}

	my @breadcrumbs;
	unless ($dir_path eq $user_path) {
		my @breadcrumb_dirs = @{$dir_path->to_rel($user_path) || []};

		while (@breadcrumb_dirs) {
			my $dirnames = join '/', @breadcrumb_dirs;
			my $dirname = pop @breadcrumb_dirs;
			next if $dirname eq '.';
			my %crumb = (
				dirname => $dirname,
				dirnames => $dirnames,
			);
			push @breadcrumbs, \%crumb;
		}
		@breadcrumbs = reverse @breadcrumbs;
	}

	$c->stash(
		template => 'files',
		page_title => 'Files',
		dir => $dir,
		redirect => $c->url_for,
		breadcrumbs => \@breadcrumbs,
		files => \@files,
	);
	return $c->render;
}

sub list_versions {
	my $c = shift;
	my $filename = $c->param('catchall');
	my $dir = $c->param('dir') || '';
	my $username = $c->session('username');

	my $user_path = $c->get_cur_user_path;
	my $dir_path = $dir ? path($user_path, $dir) : $user_path;
	my $dir_path_utf8 = $dir ? path($user_path, encode('UTF-8', $dir)) : $user_path;
	return $c->reply->not_found unless -d $dir_path;

	my %file;
	$file{abs_filename} = path($dir_path, $filename)->to_rel($user_path)->to_string;
	$file{rel_filename} = path($user_path, $filename);

	my $res = $c->ipc->send_message({
		command => 'git_log_file',
		filename => $filename,
		system_user => $username,
	});
	return $c->reply->exception($res->{error}) if $res->{error};
	$c->log->debug($res->{info});

	my @versions = @{$res->{info} || []};

	$c->stash(
		template => 'versions',
		page_title => 'File Versions',
		dir => $dir,
		redirect => $c->url_for,
		file => \%file,
		versions => \@versions,
	);
	return $c->render;
}

sub diff_to_html {
	my $chars = shift;
	my $html = '';
	$chars =~ s/&/&amp;/g;
	$chars =~ s/</&lt;/g;
	$chars =~ s/>/&gt;/g;

	for my $line (split /\n/, $chars) {
        if ($line =~ /^( |--[- ]$)/) {
			$html .= "$line\n";
		}
		elsif ($line =~ /^@@/) {
            $html .= qq{<span class="hunk-header">$line</span>\n};
        }
		elsif ($line =~ /^\+/) {
            $html .= qq{<span class="addition">$line</span>\n};
        }
		elsif ($line =~ /^-/) {
            $html .= qq{<span class="deletion">$line</span>\n};
        }
		else {
            $html .= qq{<span class="meta">$line</span>\n};
        }
    }

	$html = <<"EOF";

<section class="wide">
	<pre class="diff">$html</pre>
</section>

EOF
	return $html;
}

sub render_diff {
	my $c = shift;
	my $filename = $c->param('catchall');
	return $c->reply->not_found unless $filename;
	my $hash = $c->param('hash');
	return $c->reply->not_found unless $hash;
	my $username = $c->session('username');
	return $c->reply->not_found unless $username;

	my $res = $c->ipc->send_message({
		command => 'git_show_diff',
		system_user => $username,
		hash => $hash,
		filename => $filename,
	});
	return $c->reply->exception($res->{error}) if $res->{error};
	$c->log->debug($res->{info});

	my $diff = $res->{info};
	my $html = diff_to_html($diff);

	$c->stash(
		template => 'diff',
		page_title => "File Changes",
		filename => $filename,
		hash => $hash,
		content => $html,
	);
	return $c->render;
}

sub restore_version {
	my $c = shift;
	my $filename = $c->param('filename');
	return $c->reply->not_found unless $filename;
	my $hash = $c->param('hash');
	return $c->reply->not_found unless $hash;
	my $username = $c->session('username');
	return $c->reply->not_found unless $username;

	my $res = $c->ipc->send_message({
		command => 'git_checkout_file',
		system_user => $username,
		hash => $hash,
		filename => $filename,
	});
	return $c->reply->exception($res->{error}) if $res->{error};
	$c->log->debug($res->{info});

	$c->redirect_to('list_files', catchall => "_restore/$hash");
}

sub new_directory {
	my $c = shift;
	my $dir = $c->param('dir') // '';
	my $name = $c->param('name');
	my $username = $c->session('username');
	my $rel_path = path($dir, $name);
	my $user_path = $c->get_cur_user_path;
	my $path = path($user_path, $rel_path)->to_abs;
	my $redirect = $c->url_for('list_files', catchall => $rel_path);
	return $c->redirect_to($redirect) if -d $path;

	my $res = $c->ipc->send_message({
		command => 'make_directory',
		system_user => $username,
		filename => $path->to_string,
	});

	return $c->reply->exception($res->{error}) if $res->{error};
	$c->log->debug($res->{info});

	$c->flash(info => "Created directory $name");
	return $c->redirect_to($redirect);
}

sub link_files {
	my $c = shift;
	my $username = $c->session('username');
	my $user_path = path($ENV{BLIPTOWN_DATA_HOME}, 'users', $username);
	my $link = $c->param('link');
	return $c->reply->not_found unless $link;
	my $target = $c->param('target');
	return $c->reply->not_found unless $target;
	my $dir = $c->param('dir') || '';

	my $link_path = path($user_path, $dir, $link);
	my $target_path = path($user_path, $dir, $target);

	my $email = $c->get_user_rec->{email};

	my $res = $c->ipc->send_message({
		command => 'link_files',
		system_user => $username,
		email => $email,
		filenames => [
			{ link => $link_path->to_string, target => $target_path->to_string }
		],
	});
	return $c->reply->exception($res->{error}) if $res->{error};
	$c->log->debug($res->{info});

	return $c->redirect_to('list_files', catchall => $dir);
}

sub rename_matching_files {
	my $c = shift;
	my $username = $c->session('username');
	my $dir = $c->param('dir') // '';
	my $old = $c->param('old');
	return $c->reply->not_found unless $old;
	my $new = $c->param('new') // '';
	my $redirect = $c->param('back_to') // $c->url_for('list_files', catchall => $dir)->query(search => $new);

	my $user_path = path($ENV{BLIPTOWN_DATA_HOME}, 'users', $username);
	my $dir_path = path($user_path, $dir);
	return $c->reply->not_found unless -d $dir_path;

	my $dir_path_utf8 = path($user_path, encode('UTF-8', $dir));

	my $search_re = glob_to_regex_string($old);
	my @tree = $dir_path_utf8->list_tree({ dir => 1 })->each;
	my @old_rel_paths = grep { /$search_re/ } map { decode('UTF-8', $_->to_rel($dir_path_utf8)) } @tree;
	return $c->reply->not_found unless @old_rel_paths;

	my @rename_files;
	foreach my $old_rel (@old_rel_paths) {
		my $old_abs = path($dir_path, $old_rel)->to_abs->to_string;
		my $new_rel = $old_rel =~ s/$search_re/$new/gr;
		my $new_abs = path($dir_path, $new_rel)->to_abs->to_string;
		if (-d $new_abs && $new_abs =~ m{^\Q$old_abs\E(/|$)}) {
			$c->flash(info => "Cannot move $old into itself!");
			return $c->redirect_to($redirect);
		}
		push @rename_files, {
			old => $old_abs,
			new => $new_abs,
		}
	}

	@rename_files = sort { length $b->{old} <=> length $a->{old} } @rename_files;

	my $email = $c->get_user_rec->{email};

	my $res = $c->ipc->send_message({
		command => 'rename_files',
		system_user => $username,
		email => $email,
		filenames => \@rename_files,
	});
	return $c->reply->exception($res->{error}) if $res->{error};
	$c->log->debug($res->{info});

	my $count = scalar @rename_files;
	my $message = $count > 1 ? "$count files renamed" : "$count file renamed";
	$c->flash(info => $message);
	return $c->redirect_to($redirect);
}

sub rename_file {
	my $c = shift;
	my $username = $c->session('username');
	my $dir = $c->param('dir') || '';
	my $old = $c->param('old');
	return $c->reply->not_found unless $old;
	my $new = $c->param('new') || '';
	return $c->reply->not_found unless $new;
	my $redirect = $c->param('back_to') || $c->url_for('list_files', catchall => $dir);

	my $old_rel_path = path($dir, $old);
	my $new_rel_path = $old_rel_path =~ s/\Q$old\E/$new/gr;
	my $user_path = path($ENV{BLIPTOWN_DATA_HOME}, 'users', $username);

	my $old_abs_path = path($user_path, $old_rel_path);
	my $new_abs_path = path($user_path, $new_rel_path);

	if (-d $new_abs_path && $new_abs_path =~ m{^\Q$old_abs_path\E(/|$)}) {
			$c->flash(info => "Cannot move $old into itself!");
			return $c->redirect_to($redirect);
	}

	my $email = $c->get_user_rec->{email};

	my $res = $c->ipc->send_message({
		command => 'rename_files',
		system_user => $username,
		email => $email,
		filenames => [ {
			old => $old_abs_path->to_string,
			new => $new_abs_path->to_string,
		} ],
	});
	return $c->reply->exception($res->{error}) if $res->{error};
	$c->log->debug($res->{info});

	$c->flash(info => 'Renamed file');
	return $c->redirect_to($redirect);
}

sub delete_matching_files {
	my $c = shift;
	my $username = $c->session('username');
	my $dir = $c->param('dir') || '';
	my $pattern = $c->param('search');
	return $c->reply->not_found unless $pattern;
	my $redirect = $c->param('back_to') || $c->url_for('list_files', catchall => $dir)->query(search => $pattern);

	my $dir_path_utf8 = path($ENV{BLIPTOWN_DATA_HOME}, 'users', $username, encode('UTF-8', $dir));
	return $c->reply->not_found unless -d $dir_path_utf8;

	my $search_re = glob_to_regex_string($pattern);
	my @tree = $dir_path_utf8->list_tree({ dir => 1 })->each;
	my @rel_paths = grep { /$search_re/ } map { decode('UTF-8', $_->to_rel($dir_path_utf8)) } @tree;
	return $c->url_for('list_files', catchall => $dir)->query(search => $pattern) unless @rel_paths;

	my @abs_filenames;
	foreach my $rel_path (@rel_paths) {
		my $abs_filename = path($dir_path_utf8, $rel_path)->to_abs->to_string;
		push @abs_filenames, $abs_filename;
	}

	my $email = $c->get_user_rec->{email};

	my $res = $c->ipc->send_message({
		command => 'delete_files',
		system_user => $username,
		filenames => \@abs_filenames,
		email => $email,
	});
	return $c->reply->exception($res->{error}) if $res->{error};
	$c->log->debug($res->{info});

	my $count = @abs_filenames;
	my $message = $count > 1 ? "$count files deleted" : "$count file deleted";
	$c->flash(info => $message);
	return $c->redirect_to($redirect);
}

sub delete_file {
	my $c = shift;
	my $username = $c->session('username');
	my $dir = $c->param('dir') // '';
	my $filename = $c->param('filename');
	return $c->reply->not_found unless $filename;
	my $redirect = $c->param('back_to') || $c->url_for('list_files', catchall => $dir);

	my $path = path($ENV{BLIPTOWN_DATA_HOME}, 'users', $username, $dir, $filename);
	return $c->reply->not_found unless -e $path;

	my $email = $c->get_user_rec->{email};

	my $res = $c->ipc->send_message({
		command => 'delete_files',
		system_user => $username,
		filenames => [ $path->to_string ],
		email => $email,
	});
	return $c->reply->exception($res->{error}) if $res->{error};
	$c->log->debug($res->{info});

	$c->flash(info => 'File deleted');
	return $c->redirect_to($redirect);
}

sub upload_files {
	my $c = shift;
	my $username = $c->session('username');
	my $dir = $c->param('dir') // '';
	my $redirect = $c->param('back_to')
		// $c->url_for('list_files', catchall => '');

	my $user_path = path($ENV{BLIPTOWN_DATA_HOME}, 'users', $username);
	my $dir_path = path($user_path, $dir);

	foreach my $upload (@{$c->req->uploads || []}) {
		my $filename = $upload->filename;
		next unless $filename;
		my $path = path($dir_path, $filename);
		if (-f $path) {
			$c->flash(info => "File $filename exists!");
			$c->res->code(409);
			return $c->redirect_to($redirect);
		};
		my $blob = $upload->slurp;
		my $res = $c->ipc->send_message({
			command => 'write_blob',
			system_user => $username,
			filename => $path->to_abs->to_string,
			blob => $blob,
		});
		return $c->reply->exception($res->{error}) if $res->{error};
		$c->log->debug($res->{info});

		if ($c->app->mode eq 'production') {
			my $res = $c->file->purge_cdn_file({
				filename => $path->to_abs->to_string,
			});
			if ($res) {
				$c->log->error("CDN Purge failed: $path") unless $res->code == 200;
			}
		}
	}
	return $c->redirect_to($redirect);
}

sub download_site {
	my $c = shift;
	my $username = $c->session('username');
	my $res = $c->ipc->send_message({
		command => 'download_site',
		system_user => $username,
	});
	return $c->reply->exception($res->{error}) if $res->{error};
	$c->log->debug($res->{info});

	my $filename = $res->{info};
	my $asset = Mojo::Asset::File->new(path => $filename);

	$c->res->headers->content_type('application/gzip');
	$c->res->headers->content_disposition(
		"attachment; filename=${username}.$ENV{BLIPTOWN_DOMAIN}.tar.gz"
	);

	$c->on(
		finish => sub {
			my $res = $c->ipc->send_message({
				command => 'delete_files',
				system_user => $username,
				email => '',
				filenames => [ $filename ],
			});
			return $c->log->error($res->{error}) if $res->{error};
			$c->log->debug($res->{info});
		});

	return $c->reply->asset($asset);
}

return 1;
