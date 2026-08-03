export class GitHubClient {
  constructor({ repository, token, fetchImplementation = fetch }) {
    this.repository = repository;
    this.token = token;
    this.fetchImplementation = fetchImplementation;
  }

  async request(path, { method = "GET", body, accept = "application/vnd.github+json" } = {}) {
    const response = await this.fetchImplementation(`https://api.github.com${path}`, {
      method,
      redirect: "follow",
      headers: {
        Accept: accept,
        Authorization: `Bearer ${this.token}`,
        "Content-Type": "application/json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "health-data-importer-openrouter-reviewer",
      },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    if (!response.ok) {
      const detail = (await response.text()).slice(0, 2_000);
      throw new Error(`GitHub API ${method} ${path} failed with HTTP ${response.status}: ${detail}`);
    }
    if (response.status === 204) {
      return null;
    }
    const contentType = response.headers.get("content-type") ?? "";
    return contentType.includes("json") ? response.json() : response.text();
  }

  async paginate(path) {
    const separator = path.includes("?") ? "&" : "?";
    const results = [];
    for (let page = 1; ; page += 1) {
      const values = await this.request(`${path}${separator}per_page=100&page=${page}`);
      if (!Array.isArray(values)) {
        throw new Error(`Expected a paginated array from ${path}.`);
      }
      results.push(...values);
      if (values.length < 100) {
        return results;
      }
    }
  }

  getPullRequest(number) {
    return this.request(`/repos/${this.repository}/pulls/${number}`);
  }

  listOpenPullRequests() {
    return this.paginate(`/repos/${this.repository}/pulls?state=open`);
  }

  listReviews(number) {
    return this.paginate(`/repos/${this.repository}/pulls/${number}/reviews`);
  }

  getPullRequestDiff(number) {
    return this.request(`/repos/${this.repository}/pulls/${number}`, {
      accept: "application/vnd.github.v3.diff",
    });
  }

  async listCheckRuns(headSHA) {
    const payload = await this.request(`/repos/${this.repository}/commits/${headSHA}/check-runs?per_page=100`);
    return payload.check_runs ?? [];
  }

  getIssue(number) {
    return this.request(`/repos/${this.repository}/issues/${number}`);
  }

  listOpenIssues() {
    return this.paginate(`/repos/${this.repository}/issues?state=open`);
  }

  listIssueComments(number) {
    return this.paginate(`/repos/${this.repository}/issues/${number}/comments`);
  }

  listIssueEvents(number) {
    return this.paginate(`/repos/${this.repository}/issues/${number}/events`);
  }

  async searchCommitsForIssue(issueNumber) {
    const query = encodeURIComponent(`repo:${this.repository} "#${issueNumber}"`);
    const payload = await this.request(`/search/commits?q=${query}&per_page=100`);
    return payload.items ?? [];
  }

  submitReview(number, { commitID, event, body }) {
    return this.request(`/repos/${this.repository}/pulls/${number}/reviews`, {
      method: "POST",
      body: { commit_id: commitID, event, body },
    });
  }

  commentIssue(number, body) {
    return this.request(`/repos/${this.repository}/issues/${number}/comments`, {
      method: "POST",
      body: { body },
    });
  }

  updateIssue(number, body) {
    return this.request(`/repos/${this.repository}/issues/${number}`, {
      method: "PATCH",
      body,
    });
  }

  dispatchWorkflow(workflow, ref, inputs) {
    return this.request(`/repos/${this.repository}/actions/workflows/${workflow}/dispatches`, {
      method: "POST",
      body: { ref, inputs },
    });
  }

  async failedCheckLog(check) {
    const jobID = String(check.details_url ?? "").match(/\/job\/(\d+)/)?.[1];
    if (!jobID) {
      return "";
    }
    try {
      const text = await this.request(`/repos/${this.repository}/actions/jobs/${jobID}/logs`);
      return String(text).slice(-20_000);
    } catch (error) {
      return `Unable to download failed job log: ${error.message}`;
    }
  }
}
