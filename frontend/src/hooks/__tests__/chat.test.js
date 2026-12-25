import { renderHook, act } from '@testing-library/react-hooks';
import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { ChakraProvider } from '@chakra-ui/react';
import MessageInput from '../../components/MessageInput';
import { QueryClient, QueryClientProvider } from 'react-query';
import {
  useChat,
  useChatContext,
  useConverse,
  ChatProvider,
  __resetLinkReviewAttempt,
} from '../chat';
import apiFetch from '../../utils/apiFetch';

// Mock apiFetch and csrfStore
jest.mock('../../utils/apiFetch', () => ({
  __esModule: true,
  default: jest.fn(),
  csrfStore: {
    get: () => 'mock-csrf-token'
  }
}));

// Mock useLocation, useParams, and useQueryString
jest.mock('react-router-dom', () => ({
  useLocation: () => ({ pathname: '/' }),
  useParams: () => ({}),
}));

jest.mock('../queryString', () => ({
  __esModule: true,
  default: () => ({})
}));

// Mock fetch globally
global.fetch = jest.fn();

// Add TextEncoder/TextDecoder polyfills for Node.js environment
global.TextEncoder = global.TextEncoder || require('util').TextEncoder;
global.TextDecoder = global.TextDecoder || require('util').TextDecoder;

describe('useConverse query invalidation', () => {
  let queryClient;
  let wrapper;

  beforeEach(() => {
    queryClient = new QueryClient({
      defaultOptions: {
        queries: { retry: false },
        mutations: { retry: false },
      },
    });
    
    wrapper = ({ children }) => (
      <QueryClientProvider client={queryClient}>
        {children}
      </QueryClientProvider>
    );

    // Mock successful fetch response with streaming
    global.fetch.mockResolvedValue({
      ok: true,
      body: {
        getReader: () => ({
          read: jest.fn()
            .mockResolvedValueOnce({
              done: false,
              value: new TextEncoder().encode(JSON.stringify({
                toolUseDelta: {
                  id: 'tool-1',
                  name: 'create_folder',
                  type: 'request',
                  status: 'pending'
                }
              }) + '\n')
            })
            .mockResolvedValueOnce({
              done: false,
              value: new TextEncoder().encode(JSON.stringify({
                toolUseDelta: {
                  id: 'tool-1',
                  name: 'create_folder',
                  type: 'response',
                  status: 'success'
                }
              }) + '\n')
            })
            .mockResolvedValueOnce({
              done: true,
              value: undefined
            })
        })
      }
    });

    // Spy on query invalidation
    jest.spyOn(queryClient, 'invalidateQueries');
  });

  afterEach(() => {
    jest.clearAllMocks();
  });

  it('should invalidate user queries when folder-related write actions complete successfully', async () => {
    const { result } = renderHook(() => useConverse(), { wrapper });

    await act(async () => {
      await result.current.sendMessage('conv-123', 'Create a folder');
    });

    // Verify that user queries were invalidated
    expect(queryClient.invalidateQueries).toHaveBeenCalledWith('user');
  });

  it('should invalidate links queries when link-related write actions complete successfully', async () => {
    // Mock link-related tool
    global.fetch.mockResolvedValue({
      ok: true,
      body: {
        getReader: () => ({
          read: jest.fn()
            .mockResolvedValueOnce({
              done: false,
              value: new TextEncoder().encode(JSON.stringify({
                toolUseDelta: {
                  id: 'tool-2',
                  name: 'add_link_to_folder',
                  type: 'response',
                  status: 'success'
                }
              }) + '\n')
            })
            .mockResolvedValueOnce({
              done: true,
              value: undefined
            })
        })
      }
    });

    const { result } = renderHook(() => useConverse(), { wrapper });

    await act(async () => {
      await result.current.sendMessage('conv-456', 'Move link to folder');
    });

    // Verify that both user and links queries were invalidated
    expect(queryClient.invalidateQueries).toHaveBeenCalledWith('user');
    expect(queryClient.invalidateQueries).toHaveBeenCalledWith(['links', 'list']);
    expect(queryClient.invalidateQueries).toHaveBeenCalledWith(['links', 'detail']);
  });

  it('should not invalidate queries for read-only tools', async () => {
    // Mock read-only tool
    global.fetch.mockResolvedValue({
      ok: true,
      body: {
        getReader: () => ({
          read: jest.fn()
            .mockResolvedValueOnce({
              done: false,
              value: new TextEncoder().encode(JSON.stringify({
                toolUseDelta: {
                  id: 'tool-3',
                  name: 'get_links',
                  type: 'response',
                  status: 'success'
                }
              }) + '\n')
            })
            .mockResolvedValueOnce({
              done: true,
              value: undefined
            })
        })
      }
    });

    const { result } = renderHook(() => useConverse(), { wrapper });

    await act(async () => {
      await result.current.sendMessage('conv-789', 'Get my links');
    });

    // Verify that no queries were invalidated for read-only tools
    expect(queryClient.invalidateQueries).not.toHaveBeenCalled();
  });

  it('should not invalidate queries when tools fail', async () => {
    // Mock failed tool
    global.fetch.mockResolvedValue({
      ok: true,
      body: {
        getReader: () => ({
          read: jest.fn()
            .mockResolvedValueOnce({
              done: false,
              value: new TextEncoder().encode(JSON.stringify({
                toolUseDelta: {
                  id: 'tool-4',
                  name: 'create_folder',
                  type: 'response',
                  status: 'error'
                }
              }) + '\n')
            })
            .mockResolvedValueOnce({
              done: true,
              value: undefined
            })
        })
      }
    });

    const { result } = renderHook(() => useConverse(), { wrapper });

    await act(async () => {
      await result.current.sendMessage('conv-999', 'Create folder that will fail');
    });

    // Verify that no queries were invalidated for failed tools
    expect(queryClient.invalidateQueries).not.toHaveBeenCalled();
  });
});
describe('useConverse trigger requests', () => {
  let queryClient;
  let wrapper;

  beforeEach(() => {
    queryClient = new QueryClient({
      defaultOptions: {
        queries: { retry: false },
        mutations: { retry: false },
      },
    });

    wrapper = ({ children }) => (
      <QueryClientProvider client={queryClient}>
        {children}
      </QueryClientProvider>
    );

    global.fetch.mockResolvedValue({
      ok: true,
      body: {
        getReader: () => ({
          read: jest.fn()
            .mockResolvedValueOnce({
              done: false,
              value: new TextEncoder().encode(JSON.stringify({
                textDelta: 'Welcome back!'
              }) + '\n')
            })
            .mockResolvedValueOnce({
              done: true,
              value: undefined
            })
        })
      }
    });
  });

  afterEach(() => {
    jest.clearAllMocks();
  });

  it('sends a trigger body without a message field', async () => {
    const { result } = renderHook(() => useConverse(), { wrapper });

    await act(async () => {
      await result.current.sendMessage('conv-review', '', { trigger: 'link_review' });
    });

    expect(global.fetch).toHaveBeenCalledTimes(1);
    const [url, options] = global.fetch.mock.calls[0];
    expect(url).toBe('/api/conversations/conv-review/converse');

    const body = JSON.parse(options.body);
    expect(body.trigger).toBe('link_review');
    expect(body).not.toHaveProperty('message');
    expect(body).toHaveProperty('pageContext');
  });

  it('sends a message field and no trigger for normal messages', async () => {
    const { result } = renderHook(() => useConverse(), { wrapper });

    await act(async () => {
      await result.current.sendMessage('conv-1', 'Hello there');
    });

    const body = JSON.parse(global.fetch.mock.calls[0][1].body);
    expect(body.message).toBe('Hello there');
    expect(body).not.toHaveProperty('trigger');
  });

  it('sets upgradeRequired instead of error on HTTP 402 upgrade_required', async () => {
    global.fetch.mockResolvedValue({
      ok: false,
      status: 402,
      json: async () => ({
        message: 'Upgrade to Linksort Plus to use the assistant.',
        code: 'upgrade_required',
        feature: 'assistant',
      }),
    });

    jest.spyOn(queryClient, 'invalidateQueries');

    const { result } = renderHook(() => useConverse(), { wrapper });

    await act(async () => {
      await result.current.sendMessage('conv-1', 'Hello there');
    });

    expect(result.current.upgradeRequired).toBe(true);
    expect(result.current.status).toBe('idle');
    expect(result.current.error).toBeNull();
    expect(queryClient.invalidateQueries).toHaveBeenCalledWith(['conversations', 'detail', 'conv-1']);
    expect(queryClient.invalidateQueries).toHaveBeenCalledWith('user');

    act(() => {
      result.current.resetUpgradeRequired();
    });
    expect(result.current.upgradeRequired).toBe(false);
  });
});

describe('useChat draft preservation', () => {
  let queryClient;
  let wrapper;

  beforeEach(() => {
    const plusUser = {
      id: 'user-1',
      plan: 'plus',
      features: { assistant: true, autoTags: true, summaries: true },
    };
    window.__SERVER_DATA__ = { user: plusUser };
    queryClient = new QueryClient({
      defaultOptions: {
        queries: { retry: false, staleTime: Infinity },
        mutations: { retry: false },
      },
    });
    queryClient.setQueryData('user', plusUser);

    wrapper = ({ children }) => (
      <QueryClientProvider client={queryClient}>
        {children}
      </QueryClientProvider>
    );
  });

  afterEach(() => {
    jest.clearAllMocks();
    window.__SERVER_DATA__ = {};
  });

  it.each([
    ['interrupted reply', ''],
    ['interrupted reply', 'A newer draft'],
    ['HTTP 500', ''],
  ])('handles %s without losing the draft (%s)', async (failure, newer) => {
    const conversation = { id: 'conv-1', messages: [] };
    const key = ['conversations', 'detail', conversation.id];
    queryClient.setQueryData(['conversations', 'list'], [conversation]);
    queryClient.setQueryData(key, conversation);
    apiFetch.mockResolvedValue({ conversation });
    let finish;
    global.fetch.mockReturnValueOnce(new Promise(resolve => { finish = resolve; }));

    function Composer() {
      const chat = useChat();
      return <>
        <MessageInput onSendMessage={chat.handleSendMessage} isStreaming={chat.isStreaming} />
        <span>{chat.streamingStatus}</span>
      </>;
    }
    render(<ChakraProvider><Composer /></ChakraProvider>, { wrapper });
    const errors = () => screen.queryAllByText('Failed to send message').length;
    const previousErrors = errors();
    const input = screen.getByRole('textbox');
    fireEvent.change(input, { target: { value: 'Original question' } });
    fireEvent.click(screen.getByRole('button', { name: 'Send message' }));
    expect(input).toHaveValue('');
    if (newer) fireEvent.change(input, { target: { value: newer } });

    const read = jest.fn()
      .mockResolvedValueOnce({ value: new TextEncoder().encode('{"textDelta":"Partial"}\n{"er') })
      .mockResolvedValueOnce({ value: new TextEncoder().encode('ror":true}\n') })
      .mockResolvedValue({ done: true });
    finish(failure === 'HTTP 500'
      ? { ok: false, status: 500, json: async () => ({ message: 'Something has gone wrong' }) }
      : { ok: true, body: { getReader: () => ({ read }) } });

    await screen.findByText('error');
    await waitFor(() => expect(errors()).toBe(previousErrors + 1));
    expect(input).toHaveValue(newer || 'Original question');
    await waitFor(() => expect(queryClient.getQueryData(key).messages).toEqual([]));
  });

  it('saves unsentDraft when creating a conversation returns 402', async () => {
    const upgradeError = new Error('Upgrade to Linksort Plus');
    upgradeError.status = 402;
    upgradeError.code = 'upgrade_required';

    apiFetch.mockImplementation((url, options) => {
      if (url === '/api/conversations' && options?.method === 'POST') {
        return Promise.reject(upgradeError);
      }
      return new Promise(() => {});
    });

    const { result } = renderHook(() => useChat(), { wrapper });

    await act(async () => {
      await result.current.handleSendMessage('Summarize my saved articles');
    });

    expect(result.current.upgradeRequired).toBe(true);
    expect(result.current.unsentDraft).toBe('Summarize my saved articles');
  });
});

describe('AI consent gating in chat hooks', () => {
  let queryClient;

  function makeWrapper(user) {
    window.__SERVER_DATA__ = { user };
    queryClient = new QueryClient({
      defaultOptions: {
        queries: { retry: false, staleTime: Infinity },
        mutations: { retry: false },
      },
    });
    queryClient.setQueryData('user', user);
    return ({ children }) => (
      <QueryClientProvider client={queryClient}>
        {children}
      </QueryClientProvider>
    );
  }

  afterEach(() => {
    jest.clearAllMocks();
    window.__SERVER_DATA__ = {};
    __resetLinkReviewAttempt();
  });

  it('sets aiConsentDeclined instead of error on HTTP 403 ai_consent_declined in useConverse', async () => {
    const wrapper = makeWrapper({
      id: 'user-1',
      plan: 'plus',
      features: { assistant: true, autoTags: true, summaries: true },
      aiConsent: null,
    });
    jest.spyOn(queryClient, 'invalidateQueries');

    global.fetch.mockResolvedValue({
      ok: false,
      status: 403,
      json: async () => ({
        message: 'AI is turned off for this account.',
        code: 'ai_consent_declined',
      }),
    });

    const { result } = renderHook(() => useConverse(), { wrapper });

    await act(async () => {
      await result.current.sendMessage('conv-1', 'Hello');
    });

    expect(result.current.aiConsentDeclined).toBe(true);
    expect(result.current.upgradeRequired).toBe(false);
    expect(result.current.status).toBe('idle');
    expect(result.current.error).toBeNull();
    expect(queryClient.invalidateQueries).toHaveBeenCalledWith('user');
  });

  it('does not auto-create conversations when aiConsent.allowed is false', async () => {
    const wrapper = makeWrapper({
      id: 'user-1',
      plan: 'plus',
      features: { assistant: true, autoTags: true, summaries: true },
      aiConsent: { allowed: false, answeredAt: '2026-12-24T12:00:00Z' },
    });

    apiFetch.mockResolvedValue({ conversations: [] });

    const { result, waitForNextUpdate } = renderHook(() => useChat(), { wrapper });
    await waitForNextUpdate();

    expect(result.current.canUseAssistant).toBe(false);
    expect(result.current.aiConsentDeclined).toBe(true);
    expect(apiFetch).not.toHaveBeenCalledWith(
      '/api/conversations',
      expect.objectContaining({ method: 'POST' })
    );
  });

  it('preserves unsentDraft and sets aiConsentDeclined on stale 403 from createConversation', async () => {
    const consoleErrorSpy = jest
      .spyOn(console, 'error')
      .mockImplementation(() => {});
    const wrapper = makeWrapper({
      id: 'user-1',
      plan: 'plus',
      features: { assistant: true, autoTags: true, summaries: true },
      aiConsent: null,
    });

    const declinedError = new Error('AI is turned off for this account.');
    declinedError.status = 403;
    declinedError.code = 'ai_consent_declined';

    apiFetch.mockImplementation((url, options) => {
      if (url === '/api/conversations' && options?.method === 'POST') {
        return Promise.reject(declinedError);
      }
      return new Promise(() => {});
    });

    const { result } = renderHook(() => useChat(), { wrapper });

    await act(async () => {
      await result.current.handleSendMessage('Organize my reading list');
    });

    expect(result.current.aiConsentDeclined).toBe(true);
    expect(result.current.upgradeRequired).toBe(false);
    expect(result.current.unsentDraft).toBe('Organize my reading list');
    consoleErrorSpy.mockRestore();
  });

  it('never requests automatic link reviews when aiConsent.allowed is false', async () => {
    const originalMatchMedia = window.matchMedia;
    window.matchMedia = jest.fn().mockReturnValue({ matches: true });
    try {
      const wrapper = makeWrapper({
        id: 'user-1',
        plan: 'plus',
        features: { assistant: true, autoTags: true, summaries: true },
        aiConsent: { allowed: false, answeredAt: '2026-12-24T12:00:00Z' },
      });

      apiFetch.mockResolvedValue({ conversations: [] });

      renderHook(() => null, {
        wrapper: ({ children }) => (
          <QueryClientProvider client={queryClient}>
            <ChatProvider>{children}</ChatProvider>
          </QueryClientProvider>
        ),
      });

      await act(async () => {
        await Promise.resolve();
      });

      expect(apiFetch).not.toHaveBeenCalledWith(
        '/api/conversations/review',
        expect.anything()
      );
    } finally {
      window.matchMedia = originalMatchMedia;
    }
  });

  it('makes no request and shows no toast when handleCreateConversation is called while declined', async () => {
    const wrapper = makeWrapper({
      id: 'user-1',
      plan: 'plus',
      features: { assistant: true, autoTags: true, summaries: true },
      aiConsent: { allowed: false, answeredAt: '2026-12-24T12:00:00Z' },
    });

    apiFetch.mockResolvedValue({ conversations: [{ id: 'conv-1', messages: [] }] });

    const { result } = renderHook(() => useChat(), { wrapper });

    let created;
    await act(async () => {
      created = await result.current.handleCreateConversation();
    });

    expect(created).toBeNull();
    expect(apiFetch).not.toHaveBeenCalledWith(
      '/api/conversations',
      expect.objectContaining({ method: 'POST' })
    );
  });

  it('recovers without a page reload in useChat when user refetches from declined to allowed', async () => {
    const declinedUser = {
      id: 'user-1',
      plan: 'plus',
      features: { assistant: true, autoTags: true, summaries: true },
      aiConsent: { allowed: false, answeredAt: '2026-12-24T12:00:00Z' },
    };
    const wrapper = makeWrapper(declinedUser);

    apiFetch.mockResolvedValue({ conversations: [{ id: 'conv-1', messages: [] }] });

    const { result } = renderHook(() => useChat(), { wrapper });

    expect(result.current.aiConsentDeclined).toBe(true);
    expect(result.current.canUseAssistant).toBe(false);

    await act(async () => {
      queryClient.setQueryData('user', {
        ...declinedUser,
        aiConsent: { allowed: true, answeredAt: '2026-12-24T13:00:00Z' },
      });
    });

    expect(result.current.aiConsentDeclined).toBe(false);
    expect(result.current.canUseAssistant).toBe(true);
  });
});

describe('automatic link review when the chat comes on screen', () => {
  const originalMatchMedia = window.matchMedia;
  const conversation = { id: 'review-1', kind: 'link_review', messages: [] };
  let reviewResponse;

  function setup({ isDesktop, user = {} }) {
    window.matchMedia = jest.fn().mockReturnValue({
      matches: isDesktop,
      addEventListener: jest.fn(),
      removeEventListener: jest.fn(),
    });
    const fullUser = {
      id: 'user-1',
      plan: 'plus',
      features: { assistant: true, autoTags: true, summaries: true },
      ...user,
    };
    window.__SERVER_DATA__ = { user: fullUser };
    const queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false, staleTime: Infinity } },
    });
    queryClient.setQueryData('user', fullUser);
    return renderHook(() => useChatContext(), {
      wrapper: ({ children }) => (
        <QueryClientProvider client={queryClient}>
          <ChatProvider>{children}</ChatProvider>
        </QueryClientProvider>
      ),
    });
  }

  const settle = () =>
    act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0));
    });
  const reviewRequests = () =>
    apiFetch.mock.calls.filter(([url]) => url === '/api/conversations/review');
  const reviewTurns = () =>
    global.fetch.mock.calls.filter(
      ([url, options]) =>
        url === '/api/conversations/review-1/converse' &&
        JSON.parse(options.body).trigger === 'link_review'
    );

  beforeEach(() => {
    jest.clearAllMocks();
    window.localStorage.clear();
    __resetLinkReviewAttempt();
    reviewResponse = { conversation };
    apiFetch.mockImplementation(async (url) => {
      if (url === '/api/conversations/review') return reviewResponse;
      if (url === '/api/conversations') {
        return { conversations: [{ id: 'old-1', messages: [] }] };
      }
      return { conversation: { id: 'old-1', messages: [] } };
    });
    global.fetch.mockResolvedValue({
      ok: true,
      body: { getReader: () => ({ read: async () => ({ done: true }) }) },
    });
  });

  afterEach(() => {
    window.matchMedia = originalMatchMedia;
    window.localStorage.clear();
    window.__SERVER_DATA__ = {};
    __resetLinkReviewAttempt();
  });

  it('starts the review when the drawer opens on a small screen, not before', async () => {
    const { result } = setup({ isDesktop: false });
    await settle();
    expect(reviewRequests()).toHaveLength(0);

    act(() => result.current.openChatDrawer());
    await settle();

    expect(reviewRequests()).toHaveLength(1);
    expect(reviewTurns()).toHaveLength(1);
    expect(result.current.activeConversationId).toBe('review-1');
  });

  it('asks only once per page load when the drawer is reopened', async () => {
    reviewResponse = {}; // 204: nothing to review
    const { result } = setup({ isDesktop: false });
    act(() => result.current.openChatDrawer());
    await settle();
    act(() => result.current.closeChatDrawer());
    await settle();
    act(() => result.current.openChatDrawer());
    await settle();

    expect(reviewRequests()).toHaveLength(1);
    expect(reviewTurns()).toHaveLength(0);
  });

  it('starts the review on load when the desktop column is visible', async () => {
    setup({ isDesktop: true });
    await settle();
    expect(reviewRequests()).toHaveLength(1);
    expect(reviewTurns()).toHaveLength(1);
  });

  it('starts the review when the hidden desktop column is turned on', async () => {
    window.localStorage.setItem('isChatVisible', 'false');
    const { result } = setup({ isDesktop: true });
    await settle();
    expect(reviewRequests()).toHaveLength(0);

    act(() => result.current.toggleChatVisible());
    await settle();
    expect(reviewRequests()).toHaveLength(1);
  });

  it.each([
    ['the plan has no assistant', { features: { assistant: false } }],
    ['AI is declined', { aiConsent: { allowed: false } }],
  ])('asks for nothing when the drawer opens and %s', async (_, user) => {
    const { result } = setup({ isDesktop: false, user });
    act(() => result.current.openChatDrawer());
    await settle();
    expect(reviewRequests()).toHaveLength(0);
  });
});
