package transfer

import (
	"context"
	"os"

	"sftp-ui/backend/internal/archive"
	"sftp-ui/backend/internal/sshpool"
)

// archiveFolder stages an entire tree and publishes only after both ends of the tar stream succeed.
func (j *job) archiveFolder(b disk, src, dst string, info, old os.FileInfo, limit *bandwidth) (bool, error) {
	session, err := j.manager.pool.Get(j.batch.conn)
	if err != nil {
		return true, err
	}
	if !archive.TarAvailable(j.ctx, session) {
		if err = j.ctx.Err(); err != nil {
			return true, err
		}
		j.manager.log.Record("transfer.archive.unavailable", j.id, "")
		return false, nil
	}
	stage := temporary(dst)
	if err = b.mkdir(stage); err != nil {
		return true, err
	}
	defer b.remove(stage)
	handled, err := j.streamFolder(session, src, stage, limit)
	if j.ctx.Err() != nil {
		return true, context.Cause(j.ctx)
	}
	if !handled {
		j.manager.log.Record("transfer.archive.exec_fallback", j.id, "")
		return false, err
	}
	if err != nil {
		return true, err
	}
	if err = j.checkpoint(); err != nil {
		return true, err
	}
	if err = b.attributes(stage, info); err != nil {
		return true, err
	}
	if old == nil {
		err = b.rename(stage, dst)
	} else {
		err = b.publish(stage, dst, old)
	}
	j.manager.mu.Lock()
	j.total = j.done
	j.manager.mu.Unlock()
	return true, err
}

// streamFolder meters compressed bytes and interrupts the SSH channel on cancellation.
func (j *job) streamFolder(session *sshpool.Session, src, stage string, limit *bandwidth) (bool, error) {
	sh, err := session.SSH.NewSession()
	if err != nil {
		return false, j.ctx.Err()
	}
	defer sh.Close()
	stop := context.AfterFunc(j.ctx, func() { sh.Close() })
	defer stop()
	control := streamControl{j.ctx, limit, j.checkpoint, j.progress}
	if j.batch.direction == "upload" {
		input, err := sh.StdinPipe()
		if err != nil {
			return true, err
		}
		cmd := "mkdir -p " + archive.Quote(stage) + " && tar -xzf - -C " + archive.Quote(stage)
		if err = sh.Start(cmd); err != nil {
			return false, j.ctx.Err()
		}
		err = archive.WriteFolder(j.ctx, src, downloadWriter{control, input}, j.checkpoint)
		if err != nil {
			sh.Close()
			return true, err
		}
		if err = input.Close(); err != nil {
			return true, err
		}
	} else {
		output, err := sh.StdoutPipe()
		if err != nil {
			return true, err
		}
		if err = sh.Start("tar -czf - -C " + archive.Quote(src) + " ."); err != nil {
			return false, j.ctx.Err()
		}
		err = archive.ReadFolder(j.ctx, stage, uploadReader{control, output, 0}, j.checkpoint)
		if err != nil {
			sh.Close()
			return true, err
		}
	}
	err = sh.Wait()
	if j.ctx.Err() != nil {
		return true, j.ctx.Err()
	}
	return true, err
}
